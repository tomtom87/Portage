module Portage
  module Ucp
    # @abstract Subclass and override the methods for the capabilities you support.
    #   Unoverridden methods leave that capability out of the manifest.
    class Adapter
      # The most ids the default #lookup_catalog accepts, since it spends one
      # upstream request on each. UCP asks for at least 10.
      LOOKUP_BATCH_LIMIT = 20

      # --- Catalog (dev.ucp.shopping.catalog) ---
      # @return [Portage::Ucp::CatalogSearchResult]
      def search_catalog(query:, limit:) = not_implemented
      # nil when the product isn't found, same not-found posture as
      # get_cart/get_checkout/get_order.
      # @return [Portage::Ucp::ProductDetail, nil]
      def get_product(product_id:) = not_implemented

      # Batch fetch — same result shape as search_catalog, for a caller that
      # already has a set of product ids (e.g. hydrating a cart/order) and
      # wants one call instead of N #get_product calls. This default still
      # makes one upstream request per id, via #get_product; override it where
      # the platform has a real batch read. Ids are deduplicated, unknown ones
      # are omitted, and an error from #get_product fails the whole call.
      # @raise [Portage::Ucp::RequestTooLargeError] over LOOKUP_BATCH_LIMIT
      #   distinct ids
      # @return [Portage::Ucp::CatalogSearchResult]
      def lookup_catalog(product_ids:)
        ids = product_ids.uniq
        if ids.size > LOOKUP_BATCH_LIMIT
          raise Portage::Ucp::RequestTooLargeError,
                "lookup_catalog accepts at most #{LOOKUP_BATCH_LIMIT} product ids per call, got #{ids.size}"
        end

        details = ids.filter_map { |id| get_product(product_id: id) }.uniq { |detail| detail.product.id }
        Portage::Ucp::CatalogSearchResult.new(products: details.map(&:product), policies: batch_policies(details))
      end

      # --- Cart (dev.ucp.shopping.cart) ---
      # Full-replacement semantics, matching UCP's real cart methods: create/
      # update take the complete desired line_items list, not a single item.
      # `line_items:` is an array of request-shaped hashes (e.g.
      # `{product_id:, quantity:}`) — the adapter looks up product data and
      # builds the response's Item/Total/LineItem itself.
      # @return [Portage::Ucp::Cart]
      def get_cart(cart_id:) = not_implemented
      # `discount_codes:` is the dev.ucp.shopping.discount extension — nil
      # (the default) means the request didn't touch discounts at all; an
      # adapter that doesn't override #discount_codes_supported? never sees
      # anything but nil here (see below). Full-replacement like line_items:
      # once codes are involved, [] clears them, same as UCP's own
      # discounts_object semantics.
      # @return [Portage::Ucp::Cart]
      def create_cart(line_items:, idempotency_key:, discount_codes: nil) = not_implemented
      # @return [Portage::Ucp::Cart]
      def update_cart(cart_id:, line_items:, idempotency_key:, discount_codes: nil) = not_implemented
      # @return [Portage::Ucp::Cart]
      def cancel_cart(cart_id:, idempotency_key:) = not_implemented

      # --- Checkout (dev.ucp.shopping.checkout) ---
      # `discount_codes:` carries the same dev.ucp.shopping.discount
      # semantics as create_cart/update_cart above.
      # `fulfillment:` is the dev.ucp.shopping.fulfillment extension — nil
      # (the default) means the request didn't touch fulfillment at all; an
      # adapter that doesn't override #fulfillment_supported? never sees
      # anything but nil here (see below). On create it carries the agent's
      # desired methods (type + line_item_ids per shipping/pickup group —
      # `Portage::Ucp::FulfillmentMethod#id`/`#destinations`/`#groups` are
      # omitted since the merchant generates those); on update it carries the
      # agent's `selected_destination_id`/`selected_option_id` choices against
      # the methods/groups the merchant already returned.
      # @return [Portage::Ucp::Checkout]
      def create_checkout(line_items:, idempotency_key:, discount_codes: nil, fulfillment: nil) = not_implemented
      # @return [Portage::Ucp::Checkout]
      def get_checkout(checkout_id:) = not_implemented

      # Full-replacement, same as update_cart — line_items is required on
      # checkout update per the real spec.
      # @return [Portage::Ucp::Checkout]
      def update_checkout(checkout_id:, line_items:, idempotency_key:, discount_codes: nil, fulfillment: nil)
        not_implemented
      end

      # @param payment_token [String] single-use token from a UCP payment handler / AP2
      #   exchange — NEVER a raw PAN.
      # Re-checks stock at the point of committing money, since search_catalog/
      # get_product (dev.ucp.shopping.catalog) don't promise live inventory and
      # nothing else re-checks between browsing and buying. An adapter whose
      # platform rejects completion because a line item is out of stock or
      # otherwise unavailable should raise Portage::Ucp::OutOfStockError rather
      # than a generic/platform error, so callers can distinguish a stale-stock
      # failure from e.g. a declined payment.
      # @raise [Portage::Ucp::OutOfStockError] if a line item is no longer available
      # @param mandate [Portage::Ucp::Ap2::PaymentMandate, nil] an AP2
      #   mandate authorizing this charge, alongside or instead of relying
      #   on `payment_token` alone (design-log §33/Phase B). Validated for
      #   shape (not cryptographically) by Dispatcher#call via
      #   Ap2::MandateGuard before an adapter ever sees it. Optional and
      #   `nil` by default — no adapter in this repo has a real PSP to
      #   verify a mandate's signature against, so this is a pass-through
      #   slot, same posture as `payment_token` on this same method.
      # @return [Portage::Ucp::Checkout]
      def complete_checkout(checkout_id:, payment_token:, idempotency_key:, mandate: nil) = not_implemented
      # @return [Portage::Ucp::Checkout]
      def cancel_checkout(checkout_id:, idempotency_key:) = not_implemented

      # --- Order (dev.ucp.shopping.order) ---
      # @return [Portage::Ucp::Order, nil]
      def get_order(order_id:) = not_implemented
      # Cancels a placed order. `reason` is an optional human-readable note,
      # not a closed enum — the platform-specific enum mapping (if any) is an
      # adapter concern.
      # @return [Portage::Ucp::Order]
      def cancel_order(order_id:, idempotency_key:, reason: nil) = not_implemented
      # Requests a return for one or more order line items. `line_items` is an
      # array of request-shaped hashes (`{id:, quantity:}`, unsigned) — same
      # request/response asymmetry as `create_cart`'s `line_items:`. A return
      # is a request the merchant still has to process; it shows up as a
      # `pending` `Portage::Ucp::Adjustment` until they do.
      # @return [Portage::Ucp::Order]
      def request_return(order_id:, line_items:, idempotency_key:, reason: nil) = not_implemented
      # Refunds one or more order line items.
      # @return [Portage::Ucp::Order]
      def refund_order(order_id:, line_items:, idempotency_key:, reason: nil) = not_implemented

      # --- Reorder (app.portage-ucp.reorder — Portage extension, not part of
      # the UCP spec: dev.ucp.dev has no reorder/cart-hydration capability as
      # of the 2026-08-25 spec) ---
      # Hydrates a cart from a previous order's line items so a caller doesn't
      # have to re-walk get_order + create_cart itself. Re-checks each item's
      # current price/availability rather than replaying the order's snapshot
      # totals — order_line_item.json's totals are historical, not live, same
      # posture as complete_checkout's stock re-check above — and drops
      # anything no longer purchasable instead of failing the whole call,
      # reporting what got dropped via ReorderResult#unavailable_items.
      # @return [Portage::Ucp::ReorderResult, nil] nil if the order isn't found.
      def reorder(order_id:, idempotency_key:) = not_implemented

      # --- Order History (app.portage-ucp.order_history — Portage extension,
      # not part of the UCP spec: dev.ucp.shopping.order has no list/search
      # action as of the 2026-08-25 spec) ---
      # Newest first, at most `limit`. `query` is free text an adapter matches
      # however its platform searches (order number, product title, ...);
      # nil lists everything. An adapter may return lighter Orders than
      # #get_order (e.g. no fulfillment detail) — callers re-read one with
      # #get_order for the full record.
      # @return [Portage::Ucp::OrderList]
      def list_orders(limit:, query: nil) = not_implemented

      # --- Discount (dev.ucp.shopping.discount) ---
      # Extends Cart/Checkout with the `discount_codes:` param above rather
      # than adding actions of its own — Capability::DISCOUNT advertises off
      # this predicate instead of an overridden action method, since there's
      # no dedicated method for #advertised_for? to detect an override on.
      # @return [Boolean]
      def discount_codes_supported? = false

      # --- Fulfillment (dev.ucp.shopping.fulfillment) ---
      # Extends Checkout with the `fulfillment:` param above rather than
      # adding actions of its own — Capability::FULFILLMENT advertises off
      # this predicate instead of an overridden action method, same rationale
      # as #discount_codes_supported? above.
      # @return [Boolean]
      def fulfillment_supported? = false

      # --- Permalink (dev.ucp.shopping.permalink) ---
      # The business's browser endpoint for shopping permalinks, e.g.
      # "https://merchant.example/buy" (absolute https, no query, fragment or
      # trailing slash). The endpoint itself is a redirect route the
      # business's storefront serves, not an MCP action, so this is a
      # config-carrying predicate: nil (the default) leaves the capability
      # out, a String advertises it with `config.endpoint`.
      # @return [String, nil]
      def permalink_endpoint = nil

      # --- Identity Linking (dev.ucp.shopping.identity, OAuth 2.0) ---
      # @return [Portage::Ucp::Identity] linked profile for an exchanged OAuth token
      def link_identity(oauth_token:) = not_implemented

      # --- Payment Enrollment (app.portage-ucp.payment_enrollment — Portage
      # extension, not part of the UCP spec) ---
      # Starts a card-on-file enrollment. Card data never touches this
      # process: #create_payment_enrollment returns a `setup_url` for a
      # gateway-hosted page where the human enters their card, and the
      # caller polls #get_payment_enrollment until `status` leaves
      # "pending". See docs/plans/agentic-payments.md Phase 1.
      # @param mandate [Portage::Ucp::Ap2::PaymentMandate, nil] an AP2
      #   mandate presented at enrollment time (design-log §33/Phase B),
      #   same optional/pass-through posture as `complete_checkout`'s
      #   `mandate:` above — validated for shape by Dispatcher#call, never
      #   cryptographically, before an adapter ever sees it.
      # @return [Portage::Ucp::PaymentEnrollment]
      def create_payment_enrollment(idempotency_key:, mandate: nil) = not_implemented
      # @return [Portage::Ucp::PaymentEnrollment, nil] nil if the enrollment isn't found
      def get_payment_enrollment(enrollment_id:) = not_implemented

      # --- Payment Method / Saved Address / Shopper Data (app.portage-ucp.*
      # — Portage extensions, not part of the UCP spec) ---
      # `oauth_token:` — not `subject:` — is the authorization boundary on
      # every method below, including the two list_* reads. Mcp::Server
      # treats a call as mutating only when it takes an idempotency_key
      # (mcp/server.rb:38), and both the authorize and rate_limit guards
      # skip non-mutating calls entirely. A bare `subject:` string would let
      # any caller who knows (or guesses) a subject enumerate another
      # shopper's saved payment references and addresses — the exact risk
      # §16 (design-log.md:816-819) calls out lookups against this data for.
      # Carrying the credential on every call closes that: possession of a
      # subject grants nothing without a valid oauth_token to derive it from.
      # Do not "simplify" this back to `subject:`.
      #
      # @return [Portage::Ucp::PaymentMethodRef] stores an already-tokenized
      #   payment_token; PaymentTokenGuard runs on it via Dispatcher#call
      #   before this method is ever reached (dispatcher.rb:75), so a raw PAN
      #   never arrives here.
      def save_payment_method(oauth_token:, payment_token:, idempotency_key:) = not_implemented
      # @return [Array<Portage::Ucp::PaymentMethodRef>]
      def list_payment_methods(oauth_token:) = not_implemented
      # @return [Boolean]
      def delete_payment_method(oauth_token:, payment_method_id:, idempotency_key:) = not_implemented

      # @return [Portage::Ucp::SavedAddress]
      def save_address(oauth_token:, address:, idempotency_key:) = not_implemented
      # @return [Array<Portage::Ucp::SavedAddress>]
      def list_addresses(oauth_token:) = not_implemented
      # @return [Boolean]
      def delete_address(oauth_token:, address_id:, idempotency_key:) = not_implemented

      # Erases every payment method, address, and linked identity Portage
      # holds for this shopper. Idempotent and safe to repeat: a second call
      # on an already-erased subject returns zero counts, never raises. A
      # real adapter must forward the deletion to the PSP/platform's own
      # API — Portage core never holds the credential behind psp_reference,
      # only the opaque reference itself.
      # @return [Portage::Ucp::ShopperDataErasure]
      def delete_shopper_data(oauth_token:, idempotency_key:) = not_implemented

      private

      # A ProductDetail's policy `applies_to` paths are relative to a
      # get_product response (absent means all of it), so each is re-rooted at
      # its own product — otherwise one product's terms would claim the batch.
      def batch_policies(details)
        details.each_with_index.flat_map do |detail, index|
          detail.policies.map do |policy|
            paths = policy["applies_to"] || ["$"]
            policy.merge("applies_to" => paths.map { |path| path.sub(/\A\$(\.product\b)?/) { "$.products[#{index}]" } })
          end
        end
      end

      def not_implemented
        raise Portage::Ucp::NotImplementedError, "#{self.class} does not implement this capability"
      end
    end
  end
end
