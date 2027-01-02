# 0018. Google Consent Mode v2 in basic mode

- Status: Accepted
- Date: 2027-01-02
- Authors: Mateusz Radziul

## Context

S2-W3 requires a cookie banner compatible with Consent Mode v2, and no analytics cookies before consent. The theme
already had the banner, but nothing used the saved choice. Consent Mode passes four values to Google's tags:
`analytics_storage`, `ad_storage`, `ad_user_data` and `ad_personalization`, each `granted` or `denied`. Google does not
remember them, so the shop has to send them on every page, before the first event.

Google describes [two modes](https://developers.google.com/tag-platform/security/concepts/consent-mode), and the GA4
module (#131) has to be written for one of them.

## Options considered

**Advanced: the tag loads on every page, with everything `denied`.**

- Pro: before consent, and after a refusal, Google gets measurements without cookies and can model the missing traffic.
- Con: data about the visit (address of the page, browser, IP address of the connection) goes to Google before the
  visitor agrees to anything. This is harder to justify in the privacy policy.
- Con: every automated visit (E2E, crawl, Lighthouse, load test) would reach GA4 and would have to be filtered out.

**Basic: the tag loads only after consent (chosen).**

- Pro: without consent nothing is requested from Google. It is easy to explain and to check: no request, no cookie.
- Pro: E2E tests save a choice without analytics, so their orders stay out of GA4 (S2-W4).
- Con: visitors who refuse, or ignore the banner, are missing from the reports. The required numbers (50 sessions, 20
  purchases) have to come from visits where analytics was accepted.

**A ready-made consent module or platform.** Another dependency to explain, for what is one small script here.

## Decision

Basic mode, in `shop/themes/ciocia/templates/_partials/consent-mode.tpl`, printed in `<head>` before every other script:

1. It sends `consent default` with all four values `denied`, then `consent update` if a choice is saved.
2. The banner (`custom.js`) saves the choice through `window.ciociaConsent.save()`, which sends `consent update`.
   "Analityczne" controls `analytics_storage`, "Reklamowe" the three advertising values.
3. Withdrawing analytics sends `denied`, deletes the `_ga*` cookies and reloads the page. Google's documentation says
   its tags stop using the cookies, not that they delete them, and a loaded tag cannot be unloaded. Other open tabs of
   the shop do the same, through the browser's `storage` event.

The GA4 module uses one function, `window.ciociaConsent.onAnalytics(callback)`. The callback runs once per page, when
analytics is allowed: at once if it already is, or right after the visitor accepts. Loading `gtag.js`, `gtag('js')`,
`gtag('config')` and every event belong inside it.

## Consequences

- A tag added outside `onAnalytics` would break basic mode. `tests/e2e/consent.spec.js` fails if anything is requested
  from Google before consent.
- The tests replace Google with `tests/support/fake-gtag.js`. That the real tag reads the consent state still has to be
  checked once in Tag Assistant, with a real measurement ID (#131).
- The reload after withdrawing consent loses text typed into a form on that page, for example in checkout.
- The privacy policy promises that data is kept for 14 months, so the GA4 property must be set to that (#131).
- To change to advanced mode, the module would load the tag without waiting for `onAnalytics`, and the privacy policy
  and the test would have to change. The commands in `<head>` would stay.
