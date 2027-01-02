-- Removes what belongs to one shop and not to the catalogue: the installer's demo customers and orders, visits, logs,
-- the password and the keys. The snapshot is published in a public GitHub Release. Run by build.sh in its temporary
-- shop, never in a shop in use. build.sh then checks every table, so it fails if something is missing here.

-- The demo customer John DOE with five orders, and the GDPR module's anonymous customer (see the settings below).
-- TRUNCATE also makes the first real order number 1.
TRUNCATE ps_customer;
TRUNCATE ps_customer_group;
TRUNCATE ps_cart;
TRUNCATE ps_cart_product;
TRUNCATE ps_orders;
TRUNCATE ps_order_carrier;
TRUNCATE ps_order_detail;
TRUNCATE ps_order_history;
-- Only the addresses of customers: the others belong to manufacturers and suppliers
DELETE FROM ps_address WHERE id_customer > 0;

-- Visits and logs
TRUNCATE ps_connections;
TRUNCATE ps_connections_page;
TRUNCATE ps_connections_source;
TRUNCATE ps_guest;
TRUNCATE ps_log;
TRUNCATE ps_mail;

-- The Webservice key. On the cluster the shop makes its own from the secret at its start (webservice.php).
TRUNCATE ps_webservice_account;
TRUNCATE ps_webservice_account_shop;
TRUNCATE ps_webservice_permission;
-- Two random texts of the newsletter module: one signs links in its e-mails, the other is the secret part of the address
-- of an exported list of subscribers. `init` has to write new ones.
DELETE FROM ps_configuration WHERE name IN ('NW_SALT', 'PS_NEWSLETTER_RAND');

-- The IDs of the GDPR module's anonymous customer, who gets the carts of an erased one. That customer was deleted above,
-- and the first person who registers would get the same ID. Without these settings the module uses 0, which is nobody.
DELETE FROM ps_configuration WHERE name IN ('PSGDPR_ANONYMOUS_CUSTOMER', 'PSGDPR_ANONYMOUS_ADDRESS');

-- The back office account stays, because set-admin-password.php changes the existing one at the start of the shop.
-- Until then nobody can log in: '!' is not a hash of any password.
UPDATE ps_employee SET email = 'admin@example.com', passwd = '!';
