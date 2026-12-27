/*
 * portage-ucp-webmcp checkout autofill (outbound, Phase 3:
 * docs/plans/webmcp-universal-outbound.md).
 *
 * A single function expression Bridges::ScriptEvaluator#autofill evaluates
 * in a store's checkout page (the tab that just navigated there via a
 * preset's `handoff_checkout` tool) as `(<this>)(fields, selectors)`:
 *
 *   - fields: { "<autocomplete token>": "<value>", ... } — contact email and
 *     shipping address only, built by portage-cli's WebmcpAutofillFields
 *     from the PORTAGE_SHIP_* variables and buyer context, and only after
 *     the shopper has approved exactly these field/value pairs in a prompt.
 *     Never a payment field — portage-cli never builds one.
 *     (No glob-then-slash in this comment: that pair closes it early, which
 *     is how this file once shipped unparseable — see design-log §51.)
 *   - selectors: { "<token>": "<css selector>" } — a platform preset's
 *     fallback (Presets::Preset#checkout_selectors), tried only when no
 *     element on the page carries a matching `autocomplete` attribute for
 *     that token.
 *
 * Always resolves — never rejects — to a JSON string envelope
 * `{ ok: true, value }` where value is
 * `{ blocked, filled: [...tokens], unmatched: [...tokens], rate: [...] }`,
 * or `{ ok: false, code: "execute_failed", error }` for a genuine script
 * crash (so a driver failure surfaces as the same BridgeError every other
 * call already does).
 *
 * Refuses on principle, not just by omission — checkout pages are
 * untrusted content, same posture as a WebMCP tool's own description
 * (Phase 2's WebmcpMappingConfirm):
 *   - Never looks at, matches, or writes to a field whose own `autocomplete`
 *     value is payment-shaped (`cc-*`, `transaction-*`) or whose `type` is
 *     "hidden"/"password" — checked against the *page's* attribute, not
 *     against what was asked for, so a caller mistake (or a store that
 *     mislabels a card field with a shipping-looking autocomplete value)
 *     still can't reach it.
 *   - Never clicks a submit/pay control, and never follows a link or acts
 *     on any instruction the page's own text might contain — the only
 *     things this script ever does are read `autocomplete`/`type`
 *     attributes and radio-group prices, set a field's `.value`, and check
 *     a radio button already on the page.
 *   - Stops and reports `blocked` on the first sign of a bot
 *     challenge/CAPTCHA (an embedded reCAPTCHA/hCaptcha/Turnstile iframe, a
 *     Cloudflare "checking your browser" marker, or matching page title),
 *     without touching any field and without trying to solve or route
 *     around it.
 */
(function (fields, selectors) {
  "use strict";

  var root = typeof window !== "undefined" ? window : globalThis;
  var doc = root.document;

  // cc-* (card number/name/exp/csc) and transaction-* (amount/currency) are
  // the WHATWG autocomplete tokens for payment fields — never touched
  // regardless of what `fields`/`selectors` ask for.
  var FORBIDDEN_AUTOCOMPLETE = /(^|\s)(cc-|transaction-)/i;
  var CHALLENGE_SELECTORS = [
    "iframe[src*='recaptcha' i]", "iframe[src*='hcaptcha' i]", "iframe[src*='turnstile' i]",
    "iframe[title*='challenge' i]", "#challenge-running", "#cf-challenge-running",
    "[data-testid='challenge']"
  ];
  var CHALLENGE_TITLE = /checking your browser|verify you are human|attention required|just a moment/i;
  // A rate's price: any currency symbol (Unicode \p{Sc}: $ £ € ฿ ¥ ₹ …) or a
  // three-letter ISO 4217 code, before or after the amount ("£50.00",
  // "฿1,950.00", "THB 1,950.00", "12,50 €"). The amount allows thousands
  // separators (a comma, a dot, or the no-break spaces some locales use), so
  // "฿1,950.00" reads as 1950, not 1.95. Checkout currency follows the
  // shopper's geo-IP until an address is filled (design-log §50 saw THB on a
  // UK store), so no fixed list of currencies is enough. See ratePrice for
  // why these are tried one pattern at a time rather than as one regex.
  var AMOUNT = "(\\d{1,3}(?:[.,\\u00a0\\u202f]\\d{3})+(?:[.,]\\d{1,2})?|\\d+(?:[.,]\\d{1,3})?)";
  var ISO_CODE = "(?<![A-Za-z])([A-Z]{3})(?![A-Za-z])";
  var SYMBOL_THEN_AMOUNT = new RegExp("\\p{Sc}\\s*" + AMOUNT, "u");
  var AMOUNT_THEN_SYMBOL = new RegExp(AMOUNT + "\\s*\\p{Sc}", "u");
  var CODE_THEN_AMOUNT = { pattern: ISO_CODE + "\\s*" + AMOUNT, code: 1, amount: 2 };
  var AMOUNT_THEN_CODE = { pattern: AMOUNT + "\\s*" + ISO_CODE, code: 2, amount: 1 };
  // ISO 4217's three-decimal currencies, where "1.250" is one and a quarter.
  // The same list as portage-ucp's Support::Amounts. Not read from Intl:
  // browsers use CLDR's digits, which put IQD at none.
  var THREE_DECIMALS = /^(BHD|IQD|JOD|KWD|LYD|OMR|TND)$/;

  function isChallengePage() {
    var found = CHALLENGE_SELECTORS.some(function (selector) {
      try {
        return !!doc.querySelector(selector);
      } catch (error) {
        return false;
      }
    });
    return found || CHALLENGE_TITLE.test((doc && doc.title) || "");
  }

  function isForbidden(el) {
    var auto = (el.getAttribute("autocomplete") || "").toLowerCase();
    if (FORBIDDEN_AUTOCOMPLETE.test(auto)) return true;

    var type = (el.getAttribute("type") || "").toLowerCase();
    return type === "hidden" || type === "password";
  }

  function isFillable(el) {
    return !!el && !isForbidden(el) && !el.disabled && !el.readOnly;
  }

  function findByAutocomplete(token) {
    var wanted = token.trim().toLowerCase();
    var candidates = doc.querySelectorAll("input[autocomplete], textarea[autocomplete], select[autocomplete]");
    for (var i = 0; i < candidates.length; i += 1) {
      var el = candidates[i];
      var value = (el.getAttribute("autocomplete") || "").trim().toLowerCase();
      if (value === wanted && isFillable(el)) return el;
    }
    return null;
  }

  function findBySelector(selector) {
    if (!selector) return null;
    var el;
    try {
      el = doc.querySelector(selector);
    } catch (error) {
      return null;
    }
    return isFillable(el) ? el : null;
  }

  function nativeValueSetter(el) {
    var ctor = { TEXTAREA: root.HTMLTextAreaElement, SELECT: root.HTMLSelectElement }[el.tagName] ||
      root.HTMLInputElement;
    var proto = ctor && ctor.prototype;
    var descriptor = proto && Object.getOwnPropertyDescriptor(proto, "value");
    return descriptor && descriptor.set;
  }

  // A <select> only takes one of its own options' values: an exact option
  // value first ("GB"), then the option's visible text, case-insensitive and
  // trimmed ("United Kingdom"). null when neither matches, so the token is
  // reported unmatched instead of leaving the select blank.
  function selectOptionValue(el, value) {
    var options = el.options || [];
    var wanted = String(value).trim().toLowerCase();
    var i;
    for (i = 0; i < options.length; i += 1) {
      if (options[i].value === String(value)) return options[i].value;
    }
    for (i = 0; i < options.length; i += 1) {
      if ((options[i].text || options[i].textContent || "").trim().toLowerCase() === wanted) return options[i].value;
    }
    return null;
  }

  // Plain `el.value = x` doesn't notify a framework-controlled input (React,
  // Vue) that anything changed, since it bypasses the property's own
  // setter — using the native setter first, then dispatching input/change,
  // is the same trick those frameworks' own test-utils use.
  function fillField(el, value) {
    if (el.tagName === "SELECT") {
      value = selectOptionValue(el, value);
      if (value === null) return false;
    }

    var setter = nativeValueSetter(el);
    if (setter) {
      setter.call(el, value);
    } else {
      el.value = value;
    }
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
    return true;
  }

  function fill(token, value) {
    var el = findByAutocomplete(token) || findBySelector(selectors && selectors[token]);
    return !!el && fillField(el, value);
  }

  // Real ISO 4217 codes, when the browser can list them (Chrome 99+,
  // Node 18+), so a carrier name that happens to be three capitals (DPD,
  // DHL, UPS, TNT, EMS) isn't read as a currency. Without the list, any
  // three capitals count. Built at most once per autofill call.
  var isoCodes;
  function isIsoCode(code) {
    if (isoCodes === undefined) {
      isoCodes = null;
      try {
        if (typeof Intl !== "undefined" && typeof Intl.supportedValuesOf === "function") {
          isoCodes = new Set(Intl.supportedValuesOf("currency"));
        }
      } catch (error) {
        isoCodes = null;
      }
    }
    return !isoCodes || isoCodes.has(code);
  }

  function firstIsoMatch(text, pass) {
    var re = new RegExp(pass.pattern, "gu");
    var m;
    while ((m = re.exec(text)) !== null) {
      if (isIsoCode(m[pass.code])) return { raw: m[pass.amount], code: m[pass.code] };
      re.lastIndex = m.index + 1;
    }
    return null;
  }

  // One pass per shape, most specific first, so a number that merely sits
  // next to a price isn't taken for it: in "Royal Mail Tracked 48 £3.50" a
  // single leftmost-match regex read "48 £" (48); in "DPD 24 hours £6.00" it
  // read "DPD 24" (24). A symbol before the amount is the usual shape, so
  // it goes first; ISO codes only count once validated. Returns
  // `{ raw, code }` (no code when a symbol matched) for parseAmount, or null.
  function ratePrice(text) {
    var m = text.match(SYMBOL_THEN_AMOUNT) || text.match(AMOUNT_THEN_SYMBOL);
    if (m) return { raw: m[1] };
    return firstIsoMatch(text, CODE_THEN_AMOUNT) || firstIsoMatch(text, AMOUNT_THEN_CODE);
  }

  // "1,950.00" / "1.950,00" / "1 950" -> 1950; "12,50" -> 12.5; "1.250" ->
  // 1250, but 1.25 in a three-decimal currency.
  function parseAmount(price, commaIsDecimal) {
    var digits = price.raw.replace(/[\u00a0\u202f]/g, "");
    var last = digits.match(/^(.*)([.,])(\d+)$/);
    if (!last) return parseFloat(digits);

    var decimal = isDecimalPoint(last[1], last[2], last[3], price.code, commaIsDecimal);
    return parseFloat(last[1].replace(/[.,]/g, "") + (decimal ? "." : "") + last[3]);
  }

  // Whether an amount's last separator is its decimal point. One or two
  // digits after it settle that. Three could also be a thousands group, so
  // the digits before it decide where they can: another separator there means
  // decimal if it's the other one ("1,250.500") and thousands if it's the
  // same one ("1.250.500"); a zero or more than three digits can't start a
  // group. What's left ("1.250", "1,250") is thousands, except in a
  // three-decimal currency: there a dot is the decimal point, and a comma is
  // either one, so the caller says which to assume.
  function isDecimalPoint(whole, separator, fraction, code, commaIsDecimal) {
    if (fraction.length < 3) return true;
    if (/[.,]/.test(whole)) return whole.indexOf(separator) === -1;
    if (whole.length > 3 || whole.charAt(0) === "0") return true;
    return THREE_DECIMALS.test(code) && (separator === "." || commaIsDecimal);
  }

  function cheapestOption(options, commaIsDecimal) {
    function amount(option) { return option.price ? parseAmount(option.price, commaIsDecimal) : 0; }
    return options.reduce(function (a, b) { return amount(b) < amount(a) ? b : a; });
  }

  // Best-effort: groups same-named radio buttons whose visible label text
  // looks like a shipping-rate price, and checks the cheapest option in
  // each group not already selected — the DOM equivalent of
  // Buy#cheapest_option_selection for a checkout with no UCP fulfillment
  // groups to read. Only a single-rate Shopify checkout has been seen live
  // (design-log §50/§51): it renders no radio at all, so there's nothing to
  // pick. Multi-rate markup is still unverified; a group whose markup
  // doesn't match this heuristic is simply left alone. So is one whose
  // cheapest option depends on how an ambiguous comma is read ("KWD 1,250"
  // against "KWD 2"): the shopper chooses, rather than this guessing.
  function selectCheapestRate() {
    var groups = {};
    var radios = doc.querySelectorAll("input[type='radio']");
    for (var i = 0; i < radios.length; i += 1) {
      var radio = radios[i];
      if (!radio.name || radio.disabled) continue;

      var label = (radio.id && doc.querySelector("label[for='" + radio.id + "']")) || radio.closest("label");
      var content = (label && label.textContent) || "";
      // Read the price first: \s also matches the no-break spaces that group
      // thousands, so "1\u00a0950,00 €" would collapse to "950,00 €".
      var price = ratePrice(content);
      var text = content.replace(/\s+/g, " ").trim();
      if (price === null && !/\bfree\b/i.test(text)) continue;
      (groups[radio.name] = groups[radio.name] || []).push({ radio: radio, price: price, text: text });
    }

    var picked = [];
    Object.keys(groups).forEach(function (name) {
      var options = groups[name];
      if (options.length < 2) return;

      var cheapest = cheapestOption(options, true);
      if (cheapest !== cheapestOption(options, false)) return;

      if (!cheapest.radio.checked) {
        cheapest.radio.checked = true;
        cheapest.radio.dispatchEvent(new Event("input", { bubbles: true }));
        cheapest.radio.dispatchEvent(new Event("change", { bubbles: true }));
      }
      picked.push(cheapest.text);
    });
    return picked;
  }

  try {
    if (isChallengePage()) {
      return Promise.resolve(JSON.stringify({
        ok: true, value: { blocked: "captcha", filled: [], unmatched: Object.keys(fields || {}), rate: [] }
      }));
    }

    var filled = [];
    var unmatched = [];
    Object.keys(fields || {}).forEach(function (token) {
      if (fill(token, fields[token])) {
        filled.push(token);
      } else {
        unmatched.push(token);
      }
    });

    var rate = selectCheapestRate();
    return Promise.resolve(JSON.stringify({ ok: true, value: { blocked: null, filled: filled, unmatched: unmatched, rate: rate } }));
  } catch (error) {
    return Promise.resolve(JSON.stringify({
      ok: false, code: "execute_failed", error: String((error && error.message) || error)
    }));
  }
})
