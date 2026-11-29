#!/bin/sh
# Runs as Composer's post-install-cmd during the s2i build, so it is a PHP process
# started by the assemble script.
#
# It writes a page with two values per setting: the value seen while the build was
# running, stored in the file as a literal, and the value in effect when the page is
# requested. test_container_application.py checks the first against the PHP_* variables
# given to the build.
php -r '
$build = array();
foreach (array("memory_limit", "short_open_tag") as $key) {
    $build[$key] = ini_get($key);
}
$page  = "<?php\n";
$page .= "// Generated during the s2i build by probe.sh. Do not edit.\n";
$page .= "\$build = " . var_export($build, true) . ";\n";
$page .= "foreach (\$build as \$key => \$value) {\n";
$page .= "    echo \$key, \" build=\", \$value, \" runtime=\", ini_get(\$key), PHP_EOL;\n";
$page .= "}\n";
file_put_contents("build-time-php-settings.php", $page);
'
