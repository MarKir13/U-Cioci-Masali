<?php
// Creates the files that depend on the data in the database, which the installer creates in Stage 1. They cannot be in
// the image, because they contain the shop's address or settings. Run as www-data. Reads the database, changes nothing.
//
// Runs after the shop's domain is known: a step that sets the domain (#129) has to come before it in entrypoint.sh.

require dirname(__DIR__) . '/setup/bootstrap.php';

// Friendly addresses, product images and /api/ work only with .htaccess
if (!Tools::generateHtaccess()) {
    throw new RuntimeException('Cannot write .htaccess');
}
Tools::generateRobotsFile();
say('.htaccess and robots.txt written');

// Without these templates PrestaShop sends no e-mails. They hold the shop's address in links to icons.
// The same as `bin/console prestashop:mail:generate`, which configure-shop.php uses, except for the generator without a
// logger: with it PrestaShop writes two rows per template to the table ps_log, more than 100 at every start.
$kernel = new AppKernel('prod', false);
$kernel->boot();
$container = $kernel->getContainer();
// As in the command: hooks of modules need an employee, even one that does not exist
Context::getContext()->employee = new Employee(42);

$theme = $container->get('prestashop.core.mail_template.theme_catalog')
    ->getByName((string) Configuration::get('PS_MAIL_THEME'));
$generator = new PrestaShop\PrestaShop\Core\MailTemplate\MailTemplateGenerator(
    $container->get('prestashop.core.mail_template.mail_template_renderer')
);
foreach ($container->get('prestashop.core.admin.lang.repository')->findAll() as $language) {
    $generator->generateTemplates($theme, $language, _PS_ROOT_DIR_ . '/mails', _PS_MODULE_DIR_, true);
    say('E-mail templates generated in ' . $language->getLocale());
}
