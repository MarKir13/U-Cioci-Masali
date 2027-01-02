-- Removes what belongs to one shop and not to the catalogue: the installer's demo customers and orders, visits, logs,
-- the password and the keys. The snapshot is published in a public GitHub Release. Run by build.sh in its temporary
-- shop, never in a shop in use. build.sh then checks every table, so it fails if something is missing here.

-- The demo customer John DOE with five orders. TRUNCATE also makes the first real order number 1.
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
-- A random text of this install, used to sign links in newsletter e-mails. `init` has to write a new one.
DELETE FROM ps_configuration WHERE name = 'NW_SALT';

-- The back office account stays, because set-admin-password.php changes the existing one at the start of the shop.
-- Until then nobody can log in: '!' is not a hash of any password.
UPDATE ps_employee SET email = 'admin@example.com', passwd = '!';
