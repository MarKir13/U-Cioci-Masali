// Stands in for Google Analytics in the consent tests, so they never contact Google (issue #132).

const MEASUREMENT_ID = "G-TEST";

// Served instead of gtag.js. Like the real one, it goes through dataLayer in order and stores its cookies
// on 'config' only if analytics_storage is granted by then.
const FAKE_GTAG_JS = `
  (function () {
    var analytics = 'granted'; // Google's state when a page sends no 'default' at all
    window.dataLayer.forEach(function (command) {
      if (command[0] === 'consent' && command[2].analytics_storage) analytics = command[2].analytics_storage;
      if (command[0] === 'config' && analytics === 'granted') {
        document.cookie = '_ga=GA1.1.1.1; path=/; max-age=3600';
        document.cookie = '_ga_TEST=GS2.1.1; path=/; max-age=3600';
      }
    });
  })();`;

// Answers every request to Google itself and adds a tag to each page the way the GA4 module has to (#131),
// through window.ciociaConsent.onAnalytics. Returns the list of requests to Google, filled in as they come.
export async function fakeGoogleAnalytics(page) {
  const requests = [];
  await page.route(/^https:\/\/([^/]+\.)?(googletagmanager|google-analytics|analytics\.google|doubleclick|google)\.[a-z]+\//, async (route) => {
    const url = route.request().url();
    requests.push(url);
    await route.fulfill({ contentType: "text/javascript", body: url.includes("/gtag/js") ? FAKE_GTAG_JS : "" });
  });
  await page.addInitScript((id) => {
    globalThis.document.addEventListener("DOMContentLoaded", () => {
      globalThis.ciociaConsent?.onAnalytics(() => {
        globalThis.gtag("js", new Date());
        globalThis.gtag("config", id);
        const script = globalThis.document.createElement("script");
        script.src = `https://www.googletagmanager.com/gtag/js?id=${id}`;
        globalThis.document.head.append(script);
      });
    });
  }, MEASUREMENT_ID);
  return requests;
}

// Names of the Google Analytics cookies in the browser, sorted
export async function analyticsCookies(page) {
  const cookies = await page.context().cookies();
  return cookies.map((cookie) => cookie.name).filter((name) => name.startsWith("_ga")).sort();
}

// Commands this page has put in dataLayer, in order: ["consent", "default", {...}], ["js", ...], ...
export async function gtagCommands(page) {
  return page.evaluate(() => globalThis.dataLayer.map((command) => Array.from(command)));
}
