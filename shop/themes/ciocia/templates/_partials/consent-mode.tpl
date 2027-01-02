{**
 * Google Consent Mode v2 (issue #132, ADR 0018). Included in head.tpl before every other script, because the
 * 'default' command works only when it runs before any Google tag.
 * Basic mode: this file only queues commands in dataLayer. Nothing is loaded from Google until the visitor accepts
 * analytics cookies.
 *
 * window.ciociaConsent is the only contact point for the other scripts:
 *   read()                 the choice { necessary, analytics, ads, date }, or null before the first one
 *   save(choice)           called by the cookie notice (custom.js)
 *   onAnalytics(callback)  runs the callback once on this page, when analytics cookies are allowed: at once if they
 *                          already are, or right after the visitor accepts them. The GA4 module (#131) loads gtag.js
 *                          and sends 'js', 'config' and its events only inside it:
 *     window.ciociaConsent.onAnalytics(function () {
 *       // append <script async src="https://www.googletagmanager.com/gtag/js?id=G-...">, then:
 *       gtag('js', new Date());
 *       gtag('config', 'G-...');
 *     });
 *}
<script>
{literal}
  window.dataLayer = window.dataLayer || [];
  function gtag() { window.dataLayer.push(arguments); }

  gtag('consent', 'default', {
    analytics_storage: 'denied',
    ad_storage: 'denied',
    ad_user_data: 'denied',
    ad_personalization: 'denied'
  });

  window.ciociaConsent = (function () {
    var STORAGE_KEY = 'ciocia_cookie_consent';
    var callbacks = [];
    var choice = readStorage();

    // Storage can be blocked (private mode, site data off); then the choice lasts only for this page view.
    function readStorage() {
      try {
        return JSON.parse(window.localStorage.getItem(STORAGE_KEY));
      } catch (error) {
        return null;
      }
    }

    function analyticsAllowed() {
      return Boolean(choice && choice.analytics);
    }

    // Google does not remember the choice, so 'update' is sent on every page, not only after a click.
    function sendUpdate() {
      var ads = choice.ads ? 'granted' : 'denied';
      gtag('consent', 'update', {
        analytics_storage: choice.analytics ? 'granted' : 'denied',
        ad_storage: ads,
        ad_user_data: ads,
        ad_personalization: ads
      });
    }

    // Google stops using its cookies after a refusal but does not delete them. They are set on the widest domain
    // the browser allows, so every parent domain is tried: www.example.com, example.com, com.
    function removeAnalyticsCookies() {
      var labels = window.location.hostname.split('.');
      document.cookie.split('; ').forEach(function (cookie) {
        var name = cookie.split('=')[0];
        if (name.indexOf('_ga') !== 0) return;
        var expired = name + '=; path=/; max-age=0';
        document.cookie = expired;
        labels.forEach(function (label, i) {
          document.cookie = expired + '; domain=' + labels.slice(i).join('.');
        });
      });
    }

    function runCallbacks() {
      callbacks.splice(0).forEach(function (callback) { callback(); });
    }

    function change(newChoice) {
      var withdrawn = analyticsAllowed() && !(newChoice && newChoice.analytics);
      choice = newChoice || { necessary: true, analytics: false, ads: false };
      sendUpdate();
      if (analyticsAllowed()) {
        runCallbacks();
      } else {
        removeAnalyticsCookies();
        // A loaded tag cannot be unloaded and would keep sending cookieless pings. The new page has no tag.
        if (withdrawn) window.location.reload();
      }
    }

    if (choice) sendUpdate();
    if (!analyticsAllowed()) removeAnalyticsCookies();

    // The choice was changed in another tab of the shop
    window.addEventListener('storage', function (event) {
      if (event.key === STORAGE_KEY) change(readStorage());
    });

    return {
      read: function () { return choice; },
      save: function (newChoice) {
        newChoice.date = new Date().toISOString();
        try {
          window.localStorage.setItem(STORAGE_KEY, JSON.stringify(newChoice));
        } catch (error) { /* keep working for this page view */ }
        change(newChoice);
      },
      onAnalytics: function (callback) {
        callbacks.push(callback);
        if (analyticsAllowed()) runCallbacks();
      }
    };
  })();
{/literal}
</script>
