#!/bin/bash
# switching to https://packages.sury.org/ 
# to get the latest possible nginx & php versions for debian
#
set -euo pipefail

SUDO=""
if [ "$(whoami)" != "root" ]; then
    SUDO=sudo
fi

${SUDO} apt-get -y install apt-transport-https lsb-release ca-certificates curl gnupg2 debian-archive-keyring

## REPOS
# deb.sury.org
${SUDO} curl -sSLo /tmp/debsuryorg-archive-keyring.deb https://packages.sury.org/debsuryorg-archive-keyring.deb
${SUDO} dpkg -i /tmp/debsuryorg-archive-keyring.deb
${SUDO} sh -c 'echo "deb [signed-by=/usr/share/keyrings/debsuryorg-archive-keyring.gpg] https://packages.sury.org/php/ $(lsb_release -sc) main" > /etc/apt/sources.list.d/php.list'

# Nginx official stable
${SUDO} curl https://nginx.org/keys/nginx_signing.key | gpg --dearmor | ${SUDO} tee /usr/share/keyrings/nginx-archive-keyring.gpg >/dev/null
${SUDO} sh -c 'echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] https://nginx.org/packages/debian $(lsb_release -sc) nginx" > /etc/apt/sources.list.d/nginx.list'

${SUDO} apt-get update

## INSTALL

# Nginx + MariaDB
${SUDO} apt-get install -y nginx mariadb-server

# Redis as a persistent object cache
${SUDO} apt-get install -y redis-server redis-tools

# PHP 8.6 : Active support 31 Dec. 2028 / Security support 31 Dec. 2031 
${SUDO} apt-get install -y php8.6-cli php8.6-common php8.6-{bz2,curl,gd,imagick,imap,intl,ldap,mbstring,mysql,readline,redis,snmp,soap,xml,xmlrpc,zip}    
${SUDO} apt-get install -y php8.6-fpm

# PHP 8.5 : Active support 31 Dec. 2027 / Security support 31 Dec. 2029 
${SUDO} apt-get install -y php8.5-cli php8.5-common php8.5-{bz2,curl,gd,imagick,imap,intl,ldap,mbstring,mysql,readline,redis,snmp,soap,xml,xmlrpc,zip}    
${SUDO} apt-get install -y php8.5-fpm

## you can add other php versions, if needed :

# PHP 8.4 : Active support 31 Dec. 2026 / Security support 31 Dec. 2028 
# ${SUDO} apt-get install -y php8.4-cli php8.4-common php8.4-{apcu,bz2,curl,gd,imagick,imap,intl,ldap,mbstring,mysql,opcache,readline,snmp,soap,xml,xmlrpc,zip}    
# ${SUDO} apt-get install -y php8.4-fpm

## Installing adminer (https://adminer.org)
# Or maybe not ! I'd rather use a local BDD client from now on
# (like DBeaver for example). I'm just leaving those lines here to avoid regression. I'll let you choose & uncomment 
# if you really want it
#
# cd /var/www/html/
# ${SUDO} wget https://github.com/vrana/adminer/releases/download/v5.4.2/adminer-5.4.2.php -O adminer.php

# then, to configure all that shit, just go to
# https://www.geek17.com/fr/content/debian-11-bullseye-installer-et-configurer-la-derniere-version-de-php-8-fpm-avec-nginx-121
# and follow instructions


## CERTBOT LET'S ENCRYPT
# As we're installing a web server, we also presume that you'll want HTTPS
# comment the following lines if you don't
# source : https://certbot.eff.org/instructions?ws=nginx&os=debiantesting
${SUDO} apt-get install -y snapd
${SUDO} snap install core
${SUDO} snap refresh core
${SUDO} snap install --classic certbot
${SUDO} ln -s /snap/bin/certbot /usr/bin/certbot
${SUDO} snap set certbot trust-plugin-with-root=ok
${SUDO} certbot --nginx

# You might want to edit the following command, replacing <PLUGIN> with the name of your DNS provider, before you uncomment this line
# see https://eff-certbot.readthedocs.io/en/stable/using.html#dns-plugins
# ${SUDO} snap install certbot-dns-<PLUGIN>

# From now on, the following depends on your configuration and needs, so that the rest of the process should be done manually
# go to step 9 on https://certbot.eff.org/instructions?ws=nginx&os=debiantesting for more information.

## That's all, Folks !
