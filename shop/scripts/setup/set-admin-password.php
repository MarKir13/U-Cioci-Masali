<?php
// Sets the e-mail and password of the back office account from ADMIN_MAIL and ADMIN_PASSWORD (issue #129).
//
// Only on the cluster, from scripts/cluster/apply-settings.php on every start: a new password is a new version of the
// secret admin_password. Locally the installer creates the account, and a password changed in the back office stays.

use PrestaShop\PrestaShop\Core\Crypto\Hashing;

require __DIR__ . '/bootstrap.php';

try {
    $email = (string) getenv('ADMIN_MAIL');
    $password = (string) getenv('ADMIN_PASSWORD');
    if (!Validate::isEmail($email) || $password === '') {
        throw new RuntimeException('ADMIN_MAIL must be an e-mail address and ADMIN_PASSWORD must not be empty');
    }

    // The oldest account with all rights: the one the installer creates. Found without its e-mail, which can change.
    $id = (int) Db::getInstance()->getValue('SELECT id_employee FROM ' . _DB_PREFIX_ . 'employee'
        . ' WHERE id_profile = ' . (int) _PS_ADMIN_PROFILE_ . ' ORDER BY id_employee');
    $employee = new Employee($id);
    if (!Validate::isLoadedObject($employee)) {
        throw new RuntimeException('The database has no back office account with all rights');
    }

    // Write only what differs: a password has a different hash every time, and a new hash logs everyone out
    $hashing = new Hashing();
    $samePassword = $hashing->checkHash($password, $employee->passwd);
    if ($samePassword && $employee->email === $email && $employee->active) {
        say("Back office account $email unchanged");
        exit(0);
    }
    if (!$samePassword) {
        $employee->passwd = $hashing->hash($password);
        $employee->last_passwd_gen = date('Y-m-d H:i:s');
    }
    $employee->email = $email;
    $employee->active = true;
    mustSave($employee->update(), 'the back office account');
    say("Back office account $email updated" . ($samePassword ? '' : ', new password'));
} catch (Throwable $exception) {
    // The message never contains the password
    fwrite(STDERR, '[setup] FAILED: ' . $exception->getMessage() . PHP_EOL);
    exit(1);
}
