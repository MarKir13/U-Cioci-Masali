// Selectors for the cookie panel and its "Cookies" tab
// (shop/themes/ciocia/templates/_partials/cookie-notice.tpl).
export class CookieNotice {
  constructor(page) {
    this.page = page;
    this.panel = page.getByRole("dialog", { name: "Pliki cookies" });
    this.acceptAll = this.panel.getByRole("button", { name: "Akceptuję wszystkie" });
    this.onlyNecessary = this.panel.getByRole("button", { name: "Tylko niezbędne" });
    this.customize = this.panel.getByRole("button", { name: "Dostosuj" });
    this.analytics = this.panel.getByRole("checkbox", { name: /^Analityczne/ });
    this.ads = this.panel.getByRole("checkbox", { name: /^Reklamowe/ });
    this.saveChoice = this.panel.getByRole("button", { name: "Zapisz wybór" });
    this.reopen = page.getByRole("button", { name: "Ustawienia cookies" });
  }
}
