#!/bin/bash

# Install Additional Software v3.0
# Installs: htop, WP-CLI, Redis (with the PHP Redis extension for every installed PHP)
# Run after HestiaCP installation and cleanup
# Usage: ./install-extras.sh
#
# v3.0 Changes:
# - PHP 7.4 is no longer installed (removed from the fleet 2026-12-05; no site uses it)
# - PHP Redis extension installed for every PHP-FPM version present (was 8.3 and 7.4 only)
# - WP-CLI install check runs as www-data, never with --allow-root
#
# v2.1 Changes:
# - Writes /etc/php/<ver>/fpm/conf.d/99-php2shell.ini (session.upload_progress
#   off) for EVERY installed PHP version. Fleet mitigation for
#   CVE-2026-109619 / CVE-2026-115560; keep it even after PHP ships fixes.
# - Removed the --allow-root usage hints. Run WP-CLI as the site owner:
#   sudo -u <owner> wp ... --path=<docroot>

# DO NOT exit on errors - we handle them individually
set +e

# Suppress interactive prompts
export DEBIAN_FRONTEND=noninteractive
export DEBIAN_PRIORITY=critical

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Create log file
LOGFILE="/root/install-extras-$(date +%Y%m%d-%H%M%S).log"

# Function to log output
log_print() {
    echo -e "$1" | tee -a "$LOGFILE"
}

# Header
log_print "${GREEN}================================================${NC}"
log_print "${GREEN}  Install Additional Software v3.0${NC}"
log_print "${GREEN}  (htop + WP-CLI + Redis)${NC}"
log_print "${GREEN}================================================${NC}"
log_print ""
log_print "Log file: $LOGFILE"
log_print ""

# Step 0: Update package lists
log_print "${YELLOW}[0/6] Updating package lists...${NC}"
apt-get update -y >> "$LOGFILE" 2>&1
if [ $? -ne 0 ]; then
    log_print "${RED}✗ Failed to update package lists${NC}"
    exit 1
fi
log_print "${GREEN}✓ Package lists updated${NC}"

# Step 1: Install htop
log_print "${YELLOW}[1/6] Installing htop...${NC}"
apt-get install -y htop >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ htop installed successfully${NC}"
else
    log_print "${RED}✗ Failed to install htop${NC}"
    exit 1
fi

# Step 2: Install WP-CLI
log_print "${YELLOW}[2/6] Installing WP-CLI...${NC}"

curl -sO https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar >> "$LOGFILE" 2>&1
if [ $? -ne 0 ]; then
    log_print "${RED}✗ Failed to download WP-CLI${NC}"
    exit 1
fi

chmod +x wp-cli.phar
mv wp-cli.phar /usr/local/bin/wp

# Verify WP-CLI installation
WP_VERSION=$(runuser -u www-data -- /usr/local/bin/wp --version 2>/dev/null)
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ WP-CLI installed: $WP_VERSION${NC}"
else
    log_print "${RED}✗ WP-CLI installation failed${NC}"
    exit 1
fi

# Step 3: Install Redis server and PHP extensions
log_print "${YELLOW}[3/6] Installing Redis server and PHP extensions...${NC}"

REDIS_PKGS="redis-server"
for FPM_DIR in /etc/php/*/fpm; do
    REDIS_PKGS="$REDIS_PKGS php$(basename "$(dirname "$FPM_DIR")")-redis"
done
log_print "  → $REDIS_PKGS"
apt-get install -y $REDIS_PKGS >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ Redis server and PHP extensions installed${NC}"
else
    log_print "${RED}✗ Failed to install Redis${NC}"
    exit 1
fi

# Step 4: Configure Redis
log_print "${YELLOW}[4/6] Configuring Redis (512MB memory, LRU eviction)...${NC}"

# Set maxmemory to 512mb
sed -i 's/^# maxmemory <bytes>/maxmemory 512mb/' /etc/redis/redis.conf
# If the above didn't match (different format), try alternative
grep -q "^maxmemory " /etc/redis/redis.conf || echo "maxmemory 512mb" >> /etc/redis/redis.conf

# Set eviction policy to allkeys-lru
sed -i 's/^# maxmemory-policy noeviction/maxmemory-policy allkeys-lru/' /etc/redis/redis.conf
# If the above didn't match, try alternative
grep -q "^maxmemory-policy " /etc/redis/redis.conf || echo "maxmemory-policy allkeys-lru" >> /etc/redis/redis.conf

log_print "${GREEN}✓ Redis configured${NC}"

# Step 5: Enable and start Redis, restart PHP-FPM
log_print "${YELLOW}[5/6] Starting Redis and restarting PHP-FPM...${NC}"

systemctl enable redis-server >> "$LOGFILE" 2>&1
systemctl restart redis-server >> "$LOGFILE" 2>&1

if systemctl is-active --quiet redis-server; then
    log_print "${GREEN}✓ Redis server is running${NC}"
else
    log_print "${RED}✗ Redis server failed to start${NC}"
    exit 1
fi

# Restart PHP-FPM to load Redis extension
for FPM_DIR in /etc/php/*/fpm; do
    systemctl restart "php$(basename "$(dirname "$FPM_DIR")")-fpm" >> "$LOGFILE" 2>&1
done
log_print "${GREEN}✓ PHP-FPM services restarted${NC}"

# Verify Redis is responding
REDIS_PING=$(redis-cli ping 2>/dev/null)
if [ "$REDIS_PING" = "PONG" ]; then
    log_print "${GREEN}✓ Redis responding to ping${NC}"
else
    log_print "${RED}✗ Redis not responding${NC}"
    exit 1
fi

# Verify PHP Redis extension
if php -m | grep -q redis; then
    log_print "${GREEN}✓ PHP Redis extension loaded${NC}"
else
    log_print "${RED}✗ PHP Redis extension not loaded${NC}"
    exit 1
fi

# Step 6: session.upload_progress off for every installed PHP version
log_print "${YELLOW}[6/6] Disabling session.upload_progress for every PHP version...${NC}"
UP_FAIL=0
for FPM_DIR in /etc/php/*/fpm; do
    V=$(basename "$(dirname "$FPM_DIR")")
    echo "session.upload_progress.enabled = 0" > "$FPM_DIR/conf.d/99-php2shell.ini"
    systemctl restart "php${V}-fpm" >> "$LOGFILE" 2>&1
    if "php-fpm${V}" -i 2>/dev/null | grep -q 'session.upload_progress.enabled => Off'; then
        log_print "${GREEN}  ✓ PHP $V: upload_progress Off${NC}"
    else
        log_print "${RED}  ✗ PHP $V: upload_progress NOT confirmed Off${NC}"
        UP_FAIL=1
    fi
done
if [ $UP_FAIL -ne 0 ]; then
    log_print "${RED}✗ upload_progress mitigation incomplete${NC}"
    exit 1
fi

# Final summary
log_print ""
log_print "${GREEN}================================================${NC}"
log_print "${GREEN}  Installation Complete! v3.0${NC}"
log_print "${GREEN}================================================${NC}"
log_print ""
log_print "Software installed:"
log_print "  ✓ htop - System monitoring tool"
log_print "  ✓ WP-CLI - WordPress command-line interface"
log_print "  ✓ Redis - In-memory object cache"
log_print ""
log_print "WP-CLI status:"
log_print "  ✓ Installed at /usr/local/bin/wp"
log_print "  ✓ Usage: sudo -u <site owner> wp [command] --path=<docroot>  (never --allow-root)"
log_print ""
log_print "Redis status:"
log_print "  ✓ Server running on 127.0.0.1:6379"
log_print "  ✓ Memory limit: 512MB"
log_print "  ✓ Eviction policy: allkeys-lru"
log_print "  ✓ PHP Redis extension installed for every PHP-FPM version"
log_print ""
log_print "PHP hardening:"
log_print "  ✓ session.upload_progress Off for every installed PHP version (99-php2shell.ini)"
log_print ""
log_print "Next steps:"
log_print "  1. Verify services: systemctl status php8.3-fpm redis-server"
log_print "  2. WP-CLI: run as the site owner (see above)"
log_print "  3. Test Redis: redis-cli ping"
log_print "  4. Reload HestiaCP admin panel in browser"
log_print "  5. For WordPress Redis caching, install Redis Object Cache plugin per site"
log_print ""
log_print "Log file: $LOGFILE"
log_print ""

exit 0
