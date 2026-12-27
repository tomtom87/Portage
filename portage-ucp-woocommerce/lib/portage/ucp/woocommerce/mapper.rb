require "cgi"

module Portage
  module Ucp
    module WooCommerce
      # Converts WooCommerce Admin REST v3 (products, orders) and Store API
      # v1 (cart, checkout) response bodies into the protocol-layer value
      # objects from Portage::Ucp::ValueObjects — nothing WooCommerce-shaped
      # is allowed to leak past this file.
      #
      # `currency` is threaded in by the caller everywhere it's needed: the
      # Admin product resource doesn't carry a currency field at all (it's a
      # site-wide setting, not per-product), unlike the Store API's cart/
      # checkout responses, which do include one (`totals.currency_code`).
      module Mapper
        module_function

        def money(amount, currency)
          Portage::Ucp::Support::Amounts.money(amount, currency)
        end

        def minor_units(amount, currency)
          Portage::Ucp::Support::Amounts.decimal_to_minor(amount, currency)
        end

        def description(node)
          Portage::Ucp::Description.new(plain: node["description"])
        end

        def price(amount, currency)
          Portage::Ucp::Price.new(amount: minor_units(amount, currency), currency: currency)
        end

        # A single price node's price_range is degenerate (min == max) — WC's
        # Admin product resource has no separate low/high range field, unlike
        # a variable product's variants, which each carry their own price.
        def price_range(amount, currency)
          p = price(amount, currency)
          Portage::Ucp::PriceRange.new(min: p, max: p)
        end

        # `node["variations_detail"]` is adapter-populated, not a real WC
        # field: the Admin product resource only lists variation *ids* for a
        # variable product (`variations: [123, 124]`), so fetching full
        # variation objects is a second request the Adapter makes and merges
        # in before calling this — Mapper stays pure translation, no I/O.
        def product(node, currency:)
          Portage::Ucp::Product.new(
            id: node["id"].to_s,
            title: node["name"],
            description: description(node),
            price_range: price_range(node["price"], currency),
            variants: variants(node, currency),
            url: node["permalink"]
          )
        end

        # A simple (non-variable) product has no real variants — it's its
        # own single implicit variant, same as a single-variant Shopify
        # product using that variant's own id.
        def variants(node, currency)
          detail = node["variations_detail"]
          unless detail
            return [Portage::Ucp::Variant.new(id: node["id"].to_s, title: node["name"], description: description(node),
                                              price: price(node["price"], currency),
                                              availability: { "available" => node["stock_status"] != "outofstock" })]
          end

          detail.map { |v| variant(v, node, currency) }
        end

        def variant(node, parent_node, currency)
          title = (node["attributes"] || []).map { |a| a["option"] }.join(" / ")
          Portage::Ucp::Variant.new(
            id: node["id"].to_s, title: title, description: description(parent_node),
            price: price(node["price"], currency),
            availability: { "available" => node["stock_status"] != "outofstock" }
          )
        end

        # `id:` is caller-supplied rather than read off the response body:
        # the Store API cart has no in-body resource id, only a `cart_hash`
        # change-detection fingerprint. What actually identifies "this cart"
        # across calls is the opaque `Cart-Token` the session is keyed by
        # (see Portage::Ucp::WooCommerce::Client) — the Adapter passes that
        # token through as `id:`.
        def cart(node, id:)
          currency = node.dig("totals", "currency_code")
          Portage::Ucp::Cart.new(
            id: id,
            line_items: (node["items"] || []).map { |n| cart_line_item(n, currency) },
            currency: currency,
            totals: totals(node["totals"] || {})
          )
        end

        # `status` isn't a Store API cart field either — the Store API's
        # cart *is* the checkout, same as Shopify's Cart-as-Checkout, so the
        # adapter tracks status itself and passes it in here, same rationale
        # as `id:` above.
        def checkout(node, id:, status:, site_url:, order: nil)
          currency = node.dig("totals", "currency_code")
          Portage::Ucp::Checkout.new(
            id: id,
            status: status,
            line_items: (node["items"] || []).map { |n| cart_line_item(n, currency) },
            currency: currency,
            totals: totals(node["totals"] || {}),
            links: checkout_links(status: status, site_url: site_url, cart_token: id),
            order: order
          )
        end

        # No Store API field returns the site's actual checkout page URL —
        # `/checkout/` is WooCommerce's *default* slug, not guaranteed (a
        # store can rename it). Good-enough-not-exhaustive, same posture as
        # this adapter's other documented caveats (see README).
        #
        # The bare URL alone lands on an empty cart: the CLI's cart lives in
        # the Store API's token-based session (`Cart-Token` header), while
        # `/checkout/` reads the classic cookie-based session — two separate
        # rows in `wp_woocommerce_sessions` unless bridged. WooCommerce core
        # already ships the bridge: `WC_Session_Handler#init_session_from_request`
        # accepts the same Cart-Token JWT as a `?session=` query param and
        # clones that guest session's data into a fresh cookie session before
        # the page renders. Confirmed live (2026-09-22): opening
        # `<checkout>/?session=<token>` sets `woocommerce_items_in_cart` and
        # the cart's contents actually appear on the rendered page.
        def checkout_links(status:, site_url:, cart_token:)
          return [] if status == "completed"

          url = "#{site_url}/checkout/?session=#{CGI.escape(cart_token)}"
          [Portage::Ucp::Link.new(type: "resume-checkout", url: url)]
        end

        def cart_line_item(node, currency)
          unit_price = minor_units_from_subunits(node.dig("prices", "price"), currency,
                                                 node.dig("prices", "currency_minor_unit"))
          line_total = unit_price * node["quantity"]
          Portage::Ucp::LineItem.new(
            id: node["key"],
            item: Portage::Ucp::Item.new(id: node["id"].to_s, title: node["name"], price: unit_price,
                                         image_url: node.dig("images", 0, "thumbnail")),
            quantity: node["quantity"],
            totals: Portage::Ucp::Support::Totals.line(line_total)
          )
        end

        # Store API money fields are integers as strings (e.g. "500" for
        # $5.00), scaled by `currency_minor_unit`. That is the shop's own
        # "number of decimals" setting, 2 by default whatever the currency,
        # so a yen shop left on the default sends "500000" for ¥5000.
        def minor_units_from_subunits(amount, currency, minor_unit)
          Portage::Ucp::Support::Amounts.subunits_to_minor(amount, currency, minor_unit && (10**minor_unit))
        end

        def totals(node)
          units = node.values_at("currency_code", "currency_minor_unit")
          Portage::Ucp::Support::Totals.summary(
            subtotal: minor_units_from_subunits(node["total_items"], *units),
            tax: minor_units_from_subunits(node["total_tax"], *units),
            total: minor_units_from_subunits(node["total_price"], *units)
          )
        end

        # WooCommerce core has no per-line-item fulfillment tracking (that's
        # a shipment-tracking-plugin concern) — every line is given the same
        # coarse status derived from the order's own top-level `status`,
        # rather than a real per-line signal.
        ORDER_LINE_ITEM_STATUS = {
          "completed" => "fulfilled", "processing" => "processing", "pending" => "processing",
          "on-hold" => "processing", "cancelled" => "removed", "refunded" => "removed", "failed" => "removed"
        }.freeze

        # `permalink_url` is built from WooCommerce's documented order-
        # received URL pattern (`/checkout/order-received/{id}/?key={key}`)
        # — the Admin order resource doesn't return a ready-made link the
        # way Shopify's `statusPageUrl` does. `checkout_id` isn't a WC order
        # field at all — nothing on Order links back to the Cart-Token that
        # produced it, so the Adapter resolves it itself (tracked in-process
        # from the #complete_checkout call that created the order, since the
        # Store API's checkout response hands back the new order id right
        # then) and passes it in here, same as Shopify's Mapper.order.
        def order(node, site_url:, checkout_id: "")
          currency = node["currency"]
          subtotal = minor_units(node["total"], currency) - minor_units(node["total_tax"], currency)
          status = Portage::Ucp::Support::LineItemStatus.from_table(ORDER_LINE_ITEM_STATUS, node["status"])
          Portage::Ucp::Order.new(
            id: node["id"].to_s,
            checkout_id: checkout_id,
            permalink_url: "#{site_url}/checkout/order-received/#{node['id']}/?key=#{node['order_key']}",
            line_items: (node["line_items"] || []).map { |n| order_line_item(n, currency, status) },
            fulfillment: Portage::Ucp::Fulfillment.new,
            currency: currency,
            totals: Portage::Ucp::Support::Totals.summary(subtotal: subtotal,
                                                          total: minor_units(node["total"], currency))
          )
        end

        def order_line_item(node, currency, status)
          quantity = node["quantity"]
          fulfilled = Portage::Ucp::Support::LineItemStatus.fulfilled_quantity(status, quantity)
          line_total = minor_units(node["total"], currency)
          Portage::Ucp::OrderLineItem.new(
            id: node["id"].to_s,
            item: Portage::Ucp::Item.new(id: (node["variation_id"] || node["product_id"]).to_s, title: node["name"],
                                         price: money(node["price"], currency).amount_minor),
            quantity: { original: quantity, total: quantity, fulfilled: fulfilled },
            totals: Portage::Ucp::Support::Totals.line(line_total),
            status: status
          )
        end
      end
    end
  end
end
