if [ "x$PLATFORM" == "xel7" ]; then
  HTTPCONF_LINENO=151
elif head "/etc/redhat-release" | grep -q "^Fedora"; then
  HTTPCONF_LINENO=156
elif [ "x$PLATFORM" == "xel9" ] || [ "x$PLATFORM" == "xel10" ] ; then
  HTTPCONF_LINENO=156
else
  HTTPCONF_LINENO=154
fi

config_httpd_conf() {
  sed -i "s/^Listen 80/Listen 0.0.0.0:8080/" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s/^User apache/User default/" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s/^Group apache/Group root/" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s%^DocumentRoot \"${HTTPD_DATA_ORIG_PATH}/html\"%#DocumentRoot \"${APP_DATA}\"%" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s%^<Directory \"${HTTPD_DATA_ORIG_PATH}/html\"%<Directory \"${APP_DATA}\"%" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s%^<Directory \"${HTTPD_VAR_PATH}/html\"%<Directory \"${APP_DATA}\"%" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s%^ErrorLog \"logs/error_log\"%ErrorLog \"|/usr/bin/cat\"%" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "s%CustomLog \"logs/access_log\"%CustomLog \"|/usr/bin/cat\"%" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
  sed -i "${HTTPCONF_LINENO}s%AllowOverride None%AllowOverride All%" ${HTTPD_MAIN_CONF_PATH}/httpd.conf
}

config_ssl_conf() {
  sed -i -E "s/^Listen 443/Listen 0.0.0.0:8443/" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
  sed -i -E "s/_default_:443/_default_:8443/" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
  sed -i -E "s!^(\s*CustomLog)\s+\S+!\1 |/usr/bin/cat!" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
  sed -i -E "s!^(\s*TransferLog)\s+\S+!\1 |/usr/bin/cat!" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
  sed -i -E "s!^(\s*ErrorLog)\s+\S+!\1 |/usr/bin/cat!" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
}

config_modules_conf() {
  if [ -d "/run/php-fpm" ]; then
    echo "LoadModule mpm_event_module modules/mod_mpm_event.so" > "${HTTPD_MODULES_CONF_D_PATH}/00-mpm.conf"
  else
    # overwrite default rhel-8 mpm mode
    echo "LoadModule mpm_prefork_module modules/mod_mpm_prefork.so" > "${HTTPD_MODULES_CONF_D_PATH}/00-mpm.conf"
  fi
}

config_general() {
  config_httpd_conf
  config_ssl_conf
  config_modules_conf
  if [ -d "/run/php-fpm" ]; then
    sed -i -E "/php_value\[session.save_path\]/d" ${PHP_FPM_CONF_D_PATH}/${PHP_FPM_CONF_FILE}
    sed -e '/catch_workers_output/d' -e '/error_log/d' -i ${PHP_FPM_CONF_D_PATH}/${PHP_FPM_CONF_FILE}
    if [ "${PHP_CLEAR_ENV:-ON}" == "OFF" ]; then
      echo "Setting clear_env to no in assemble script"
      sed -e 's/^[;]*\s*clear_env\s*=.*$/clear_env = no/' -i ${PHP_FPM_CONF_D_PATH}/${PHP_FPM_CONF_FILE}
    fi
  else
    sed -i '/php_value session.save_/d' ${HTTPD_MAIN_CONF_D_PATH}/${PHP_HTTPD_CONF_FILE}
  fi
  head -n${HTTPCONF_LINENO} ${HTTPD_MAIN_CONF_PATH}/httpd.conf | tail -n1 | grep "AllowOverride All" || exit 1
  echo "IncludeOptional ${APP_ROOT}/etc/conf.d/*.conf" >> ${HTTPD_MAIN_CONF_PATH}/httpd.conf
}

function log_info {
  echo "---> `date +%T`     $@"
}

function log_and_run {
  log_info "Running $@"
  "$@"
}

function log_volume_info {
  CONTAINER_DEBUG=${CONTAINER_DEBUG:-}
  if [[ "${CONTAINER_DEBUG,,}" != "true" ]]; then
    return
  fi

  log_info "Volume info for $@:"
  set +e
  log_and_run mount
  while [ $# -gt 0 ]; do
    log_and_run ls -alZ $1
    shift
  done
  set -e
}

# Default values for the php.ini environment variables, all taken from php defaults.
# Shared by the run script (for the web server) and by the assemble script (for the build).
function set_php_ini_defaults() {
  export ERROR_REPORTING=${ERROR_REPORTING:-E_ALL & ~E_NOTICE}
  export DISPLAY_ERRORS=${DISPLAY_ERRORS:-ON}
  export DISPLAY_STARTUP_ERRORS=${DISPLAY_STARTUP_ERRORS:-OFF}
  export TRACK_ERRORS=${TRACK_ERRORS:-OFF}
  export HTML_ERRORS=${HTML_ERRORS:-ON}
  export INCLUDE_PATH=${INCLUDE_PATH:-.:/opt/app-root/src:${PHP_DEFAULT_INCLUDE_PATH}}
  export PHP_MEMORY_LIMIT=${PHP_MEMORY_LIMIT:-128M}
  export SESSION_NAME=${SESSION_NAME:-PHPSESSID}
  export SESSION_HANDLER=${SESSION_HANDLER:-files}
  export SESSION_PATH=${SESSION_PATH:-/tmp/sessions}
  export SESSION_COOKIE_DOMAIN=${SESSION_COOKIE_DOMAIN:-}
  export SESSION_COOKIE_HTTPONLY=${SESSION_COOKIE_HTTPONLY:-}
  export SESSION_COOKIE_SECURE=${SESSION_COOKIE_SECURE:-0}
  export SHORT_OPEN_TAG=${SHORT_OPEN_TAG:-OFF}

  # TODO should be dynamically calculated based on container memory limit/16
  export OPCACHE_MEMORY_CONSUMPTION=${OPCACHE_MEMORY_CONSUMPTION:-128}

  export OPCACHE_REVALIDATE_FREQ=${OPCACHE_REVALIDATE_FREQ:-2}
  export OPCACHE_MAX_FILES=${OPCACHE_MAX_FILES:-4000}
}

# Renders the php.ini templates into the given directory.
function render_php_ini() {
  local target_dir="$1"
  mkdir -p "${target_dir}/php.d"
  envsubst < /opt/app-root/etc/php.ini.template > "${target_dir}/php.ini"
  envsubst < /opt/app-root/etc/php.d/10-opcache.ini.template > "${target_dir}/php.d/10-opcache.ini"
}

# For the assemble script only.
#
# Makes the PHP_* environment variables from .s2i/environment apply to the PHP commands run
# during the build (Composer, post-assemble scripts). The templates are rendered into a
# temporary directory and nothing is written under ${PHP_SYSCONF_PATH}, so the application
# image keeps the distribution's php.ini until the run script renders its own.
function php_ini_for_build() {
  set_php_ini_defaults

  local build_ini_dir
  build_ini_dir=$(mktemp -d /tmp/php-build-XXXXXX)
  render_php_ini "${build_ini_dir}"

  # The run script replaces the distribution's 10-opcache.ini with the template, so only one
  # of the two exists at runtime. During the build both are read, and the template would load
  # the opcache extension a second time on platforms where it is a separate module. Dropping
  # that line leaves only the opcache settings, which are applied because they are parsed
  # after the distribution's file.
  sed -i -E '/^[[:space:]]*zend_extension[[:space:]]*=/d' "${build_ini_dir}/php.d/10-opcache.ini"

  # The distribution's php.d directory stays first in the scan path, so every extension
  # configured there (opcache among them) is loaded exactly as it is without this function.
  # A PHPRC or PHP_INI_SCAN_DIR set by the user is kept, as the run script keeps it.
  export PHPRC=${PHPRC:-${build_ini_dir}/php.ini}
  export PHP_INI_SCAN_DIR=${PHP_INI_SCAN_DIR:-${PHP_SYSCONF_PATH}/php.d:${build_ini_dir}/php.d}
}

# get_matched_files finds file for image extending
function get_matched_files() {
  local custom_dir default_dir
  custom_dir="$1"
  default_dir="$2"
  files_matched="$3"
  find "$default_dir" -maxdepth 1 -type f -name "$files_matched" -printf "%f\n"
  [ -d "$custom_dir" ] && find "$custom_dir" -maxdepth 1 -type f -name "$files_matched" -printf "%f\n"
}

# process_extending_files process extending files in $1 and $2 directories
# - source all *.sh files
#   (if there are files with same name source only file from $1)
function process_extending_files() {
  local custom_dir default_dir
  custom_dir=$1
  default_dir=$2

  while read filename ; do
    echo "=> sourcing $filename ..."
    # Custom file is prefered
    if [ -f $custom_dir/$filename ]; then
      source $custom_dir/$filename
    elif [ -f $default_dir/$filename ]; then
      source $default_dir/$filename
    fi
  done <<<"$(get_matched_files "$custom_dir" "$default_dir" '*.sh' | sort -u)"
}

# process extending config files in $1 and $2 directories
# - expand variables in *.conf and copy the files into /opt/app-root/etc/httpd.d directory
#   (if there are files with same name source only file from $1)
function process_extending_config_files() {
  local custom_dir default_dir
  custom_dir=$1
  default_dir=$2

  while read filename ; do
    echo "=> sourcing $filename ..."
    # Custom file is prefered
    if [ -f $custom_dir/$filename ]; then
       envsubst < $custom_dir/$filename > ${HTTPD_CONFIGURATION_PATH}/$filename
    elif [ -f $default_dir/$filename ]; then
       envsubst < $default_dir/$filename > ${HTTPD_CONFIGURATION_PATH}/$filename
    fi
  done <<<"$(get_matched_files "$custom_dir" "$default_dir" '*.conf' | sort -u)"
}

# Copy config files from application to the location where httpd expects them
# Param sets the directory where to look for files
# This function was taken from httpd container
process_config_files() {
  local dir=${1:-.}
  if [ -d ${dir}/httpd-cfg ]; then
    echo "---> Copying httpd configuration files..."
    if [ "$(ls -A ${dir}/httpd-cfg/*.conf)" ]; then
      cp -v ${dir}/httpd-cfg/*.conf "${HTTPD_CONFIGURATION_PATH}"/
      rm -rf ${dir}/httpd-cfg
    fi
  fi
}

# Copy SSL files provided in application source
# This function was taken from httpd container
process_ssl_certs() {
  local dir=${1:-.}
  if [ -d ${dir}/httpd-ssl/private ] && [ -d ${dir}/httpd-ssl/certs ]; then
    echo "---> Looking for SSL certs for httpd..."
    cp -r ${dir}/httpd-ssl ${APP_ROOT}
    local ssl_cert="$(ls -A ${APP_ROOT}/httpd-ssl/certs/*.pem | head -n 1)"
    local ssl_private="$(ls -A ${APP_ROOT}/httpd-ssl/private/*.pem | head -n 1)"
    if [ -f "${ssl_cert}" ] ; then
      # do sed for SSLCertificateFile and SSLCertificateKeyFile
      echo "---> Setting SSL cert file for httpd..."
      sed -i -e "s|^SSLCertificateFile .*$|SSLCertificateFile ${ssl_cert}|" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
      if [ -f "${ssl_private}" ]; then
        echo "---> Setting SSL key file for httpd..."
        sed -i -e "s|^SSLCertificateKeyFile .*$|SSLCertificateKeyFile ${ssl_private}|" ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
      else
        echo "---> Removing SSL key file settings for httpd..."
        sed -i '/^SSLCertificateKeyFile .*/d'  ${HTTPD_MAIN_CONF_D_PATH}/ssl.conf
      fi
    fi
    rm -rf ${dir}/httpd-ssl
  fi
}

