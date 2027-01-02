import { test, expect } from "../support/fixtures.js";
import { CookieNotice } from "../pages/cookie-notice.js";
import { analyticsCookies, fakeGoogleAnalytics, gtagCommands } from "../support/fake-gtag.js";

// Google Consent Mode v2 in basic mode (issue #132, ADR 0018). Google is replaced by support/fake-gtag.js.
test.use({ acceptCookies: false });

const consentState = (analytics, ads) => ({
  analytics_storage: analytics,
  ad_storage: ads,
  ad_user_data: ads,
  ad_personalization: ads,
});
const DEFAULT = ["consent", "default", consentState("denied", "denied")];
const update = (analytics, ads) => ["consent", "update", consentState(analytics, ads)];
const GA_COOKIES = ["_ga", "_ga_TEST"];

test.describe("cookie consent", () => {
  let google;
  let notice;

  test.beforeEach(async ({ page }) => {
    google = await fakeGoogleAnalytics(page);
    notice = new CookieNotice(page);
    await page.goto("/");
    await expect(notice.panel).toBeVisible();
  });

  test("before a choice and after a refusal nothing is loaded from Google and no _ga cookie is set", async ({ page, consoleErrors }) => {
    expect(await gtagCommands(page)).toEqual([DEFAULT]);
    expect(await analyticsCookies(page)).toEqual([]);

    await notice.onlyNecessary.click();
    await expect(notice.panel).toBeHidden();
    expect(await gtagCommands(page)).toEqual([DEFAULT, update("denied", "denied")]);

    await page.reload();
    await expect(notice.reopen).toBeVisible();
    await expect(notice.panel).toBeHidden();
    expect(await gtagCommands(page)).toEqual([DEFAULT, update("denied", "denied")]);
    expect(await analyticsCookies(page)).toEqual([]);
    expect(google).toEqual([]);
    expect(consoleErrors).toEqual([]);
  });

  test("accepting all loads the tag at once, and on the next page after the saved consent", async ({ page }) => {
    await notice.acceptAll.click();
    await expect.poll(() => analyticsCookies(page)).toEqual(GA_COOKIES);
    expect(google).toHaveLength(1);

    await page.reload();
    await expect.poll(() => google.length).toBe(2);
    const commands = await gtagCommands(page);
    expect(commands.slice(0, 2)).toEqual([DEFAULT, update("granted", "granted")]);
    expect(commands.slice(2).map(([name]) => name)).toEqual(["js", "config"]);
  });

  test("the custom choice is passed on separately for analytics and ads", async ({ page }) => {
    await notice.customize.click();
    await notice.ads.check();
    await notice.saveChoice.click();
    expect((await gtagCommands(page)).at(-1)).toEqual(update("denied", "granted"));
    expect(google).toEqual([]);

    await notice.reopen.click();
    await expect(notice.ads).toBeChecked();
    await notice.ads.uncheck();
    await notice.analytics.check();
    await notice.saveChoice.click();
    await expect.poll(() => analyticsCookies(page)).toEqual(GA_COOKIES);
    expect(await gtagCommands(page)).toContainEqual(update("granted", "denied"));
  });

  test("withdrawing consent in the Cookies tab removes the _ga cookies and the tag", async ({ page }) => {
    await notice.acceptAll.click();
    await expect.poll(() => analyticsCookies(page)).toEqual(GA_COOKIES);

    await notice.reopen.click();
    await Promise.all([page.waitForEvent("load"), notice.onlyNecessary.click()]);
    await expect(notice.reopen).toBeVisible();
    expect(await gtagCommands(page)).toEqual([DEFAULT, update("denied", "denied")]);
    expect(await analyticsCookies(page)).toEqual([]);
    expect(google).toHaveLength(1);
  });

  test("withdrawing consent works in the other open tabs too", async ({ page, context }) => {
    await notice.acceptAll.click();
    await expect.poll(() => analyticsCookies(page)).toEqual(GA_COOKIES);
    const otherTab = await context.newPage();
    await otherTab.goto("/");

    const reloaded = page.waitForEvent("load");
    const otherNotice = new CookieNotice(otherTab);
    await otherNotice.reopen.click();
    await otherNotice.onlyNecessary.click();
    await reloaded;
    expect(await gtagCommands(page)).toEqual([DEFAULT, update("denied", "denied")]);
    expect(await analyticsCookies(page)).toEqual([]);
  });

  test("the panel works with the keyboard at 360 px", async ({ page }) => {
    await page.setViewportSize({ width: 360, height: 740 });
    await notice.customize.focus();
    await page.keyboard.press("Enter");
    await expect(notice.customize).toHaveAttribute("aria-expanded", "true");
    await page.keyboard.press("Tab");
    await expect(notice.analytics).toBeFocused();
    await page.keyboard.press("Space");
    await page.keyboard.press("Tab");
    await page.keyboard.press("Tab");
    await expect(notice.saveChoice).toBeFocused();
    await expect(notice.saveChoice).toBeInViewport({ ratio: 1 });
    await page.keyboard.press("Enter");
    await expect(notice.reopen).toBeFocused();
    await expect.poll(() => analyticsCookies(page)).toEqual(GA_COOKIES);

    // Escape closes the reopened panel and keeps the choice
    await page.keyboard.press("Enter");
    await expect(notice.acceptAll).toBeFocused();
    await page.keyboard.press("Escape");
    await expect(notice.panel).toBeHidden();
    await expect(notice.reopen).toBeFocused();
    expect(await analyticsCookies(page)).toEqual(GA_COOKIES);
  });
});
