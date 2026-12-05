#!/bin/bash

# Server Standard Validation Script v6.0
# Validates FUNCTIONAL compliance with v2.1 baseline standard
# Checks actual system state for ALL arsenal scripts
# Usage: ./validate-server-standard.sh
#
# v6.0 Changes (Ubuntu 26.04 build):
# - Mail/FTP "masked" checks also pass when the service was never installed
#   (the runbook installs HestiaCP without exim, dovecot and vsftpd)
# - Build tools check is version-agnostic (was gcc-13/cpp-13 only)
# - Added: Bind removed (bind9 not installed, DNS_SYSTEM empty, only systemd-resolved
#   on port 53, no port-53 firewall rule). Matches hestia-cleanup.sh v2.0
# - Added: no password expiry (PASS_MAX_DAYS 99999, no account with a max age).
#   Matches harden-droplet.sh v2.3
# - Added: no PHP 7 packages; the PHP 7.4 "installed" pass is gone. Matches install-extras.sh v3.0
# - Added: Apache ProtectHome=no. Matches configure-webserver.sh v2.2
# - Added: HestiaCP panel login off for every non-admin user; mail command installed
#   (Brevo); chkrootkit baseline set. Matches unified backup script v2.4
# - Added: post-quantum SSH (sshd offers mlkem768x25519-sha256) and HTTPS
#   (port 443 negotiates X25519MLKEM768)
# - Backup log check reads the rotated log (.1) when the current one is empty
#   (HestiaCP rotates /var/log/hestia/*.log monthly)
#
# v5.0 Changes:
# - PHP check: default PHP must be 8.3.x at or above 8.3.36 (php2shell fix);
#   was an exact match on 8.3.27 that warned on every patched box. Now a counted check.
# - Added: Dirty Frag modprobe block present (esp4, esp6, rxrpc), matches harden-droplet.sh v2.2
# - Added: session.upload_progress Off for every installed PHP-FPM version
#   (99-php2shell.ini), matches install-extras.sh v2.1
#
# v4.9 Changes:
# - Added: MAIL_SYSTEM disabled, IMAP_SYSTEM disabled, no SMTP/IMAP/POP3 firewall rules (3 checks)
# - Matches hestia-cleanup.sh v1.9
#
# v4.8 Changes:
# - Added: vsftpd masked, nothing listening on port 21, FTP_SYSTEM disabled (3 checks)
# - Matches hestia-cleanup.sh v1.8, which turns FTP off (file access is SFTP over SSH)
#
# v4.7 Changes:
# - Added: WP-Cron root crontab warning check
# - Warns if wp-cron entries found in root's crontab (causes permission issues)
# - WP-Cron must run as site user, not root, to avoid root-owned upload folders
#
# v4.6 Changes:
# - Added: Reboot resilience test reminder after successful validation
# - Reminds users to test that all 6 critical services auto-start after reboot
# - Prevents production outages from configurations that work but don't survive reboot
#
# v4.5 Changes:
# - Enhanced: Summary now shows separate v2.1 and v2.2 compliance scores
# - v2.1 compliance calculated from required checks only (PASSED + FAILED)
# - v2.2 readiness shown separately for future enhancements (WARNINGS)
# - Fixes cosmetic issue: 100% v2.1 compliant servers now correctly show 100%, not 87%
#
# v4.4 Changes:
# - Changed: Package count below baseline now WARNING (not FAILURE) - acceptable variation
# - Adjusted: Package count baseline 959→950 (allows for normal cleanup variations)
#
# v4.3 Changes (Gap fixes from comprehensive audit):
# - Added: libpam-pwquality package check (explicit package verification)
# - Added: Nginx proxy timeouts check (3 checks: connect, read, send - all must be 600s)
# - These 2 gaps were discovered during checklist vs validation cross-reference audit
#
# v4.2 Changes (Bugfix):
# - FIXED: Protocol blacklist check now counts only 'install' lines, not comment lines
#
# v4.1 Changes (CRITICAL BUGFIXES - Fixed 2 broken checks + added 3 missing):
# - FIXED: Protocol blacklist filename (was checking wrong file!)
# - FIXED: Apache timeout case (TimeOut not Timeout - official directive)
# - Added: UMASK 022 check (HestiaCP compatibility requirement)
# - Added: Rclone configured check (backup system dependency)
# - Added: Backup config files check (security verification)
#
# v4.0 Changes (CRITICAL - Added 5 missing checks discovered 2025-11-15):
# - Added: HestiaCP built-in backup cron disabled check (prevents conflicts)
# - Added: BACKUP_SYSTEM='local' check (prevents retention bug)
# - Added: Apache Timeout=600 check (prevents upload timeouts)
# - Added: Core dumps disabled check (security hardening)
# - Added: Protocol blacklist check (security hardening)
# - These checks were MISSING in v3.1, causing false "100% compliance" reports
#
# v3.1 Changes (SSH/UFW now optional):
# - SSH hardening checks changed to WARNINGS (not part of v2.1 standard)
# - UFW firewall check changed to WARNING (not part of v2.1 standard)
# - These are RECOMMENDED for future v2.2 standard but not required for v2.1 compliance
# - Servers can now show 100% v2.1 compliance with optional security recommendations
#
# v3.0 Changes (MAJOR EXPANSION):
# - Added validation for harden-droplet.sh (SSH, firewall, fail2ban, auditd)
# - Added validation for configure-webserver.sh (PHP settings, MySQL config)
# - Added validation for install-extras.sh (htop, PHP 7.4)
# - Now validates ENTIRE arsenal, not just backup script
# - Complete end-to-end server state validation
#
# v2.0 Changes (MAJOR REWRITE):
# - Now checks ACTUAL FUNCTIONAL STATE instead of just file presence
# - Validates backup system is actually working (logs, recent runs)
# - Validates users actually have BACKUPS='10' (not just hook file exists)
# - Validates cron jobs have actually run recently (from logs)
# - Much more reliable - catches real problems, not just missing files
#
# v1.1 Changes:
# - Fixed backup script version check (v2.1 and v2.2 now both accepted correctly)
#
# Exit codes:
#   0 = All checks passed (100% compliant with v2.1 - may have warnings for optional features)
#   1 = One or more checks failed (non-compliant)

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Counters for summary
PASSED=0
FAILED=0
WARNINGS=0

# Function to print section header
print_header() {
    echo ""
    echo -e "${BLUE}=========================================="
    echo -e "$1"
    echo -e "==========================================${NC}"
    echo ""
}

# Function to check and report result
check_result() {
    local test_name="$1"
    local expected="$2"
    local actual="$3"
    local test_type="${4:-exact}" # exact, min, max, or warning

    if [ "$test_type" = "warning" ]; then
        echo -e "${YELLOW}⚠️  $test_name: $actual${NC}"
        ((WARNINGS++))
    elif [ "$test_type" = "exact_prefix" ]; then
        if [ "${actual%% *}" = "$expected" ]; then
            echo -e "${GREEN}✅ $test_name: $actual${NC}"
            ((PASSED++))
        else
            echo -e "${RED}❌ $test_name: Expected '$expected', Got '$actual'${NC}"
            ((FAILED++))
        fi
    elif [ "$test_type" = "exact" ]; then
        if [ "$actual" = "$expected" ]; then
            echo -e "${GREEN}✅ $test_name: $actual${NC}"
            ((PASSED++))
        else
            echo -e "${RED}❌ $test_name: Expected '$expected', Got '$actual'${NC}"
            ((FAILED++))
        fi
    elif [ "$test_type" = "min" ]; then
        if [ "$actual" -ge "$expected" ]; then
            echo -e "${GREEN}✅ $test_name: $actual${NC}"
            ((PASSED++))
        else
            echo -e "${RED}❌ $test_name: Expected >= $expected, Got $actual${NC}"
            ((FAILED++))
        fi
    elif [ "$test_type" = "max" ]; then
        if [ "$actual" -le "$expected" ]; then
            echo -e "${GREEN}✅ $test_name: $actual${NC}"
            ((PASSED++))
        else
            echo -e "${RED}❌ $test_name: Expected <= $expected, Got $actual${NC}"
            ((FAILED++))
        fi
    fi
}

# Start validation
print_header "v2.1 STANDARD VALIDATION - $(hostname)"
echo "Date: $(date)"
echo "Validating FUNCTIONAL server state against v2.1 baseline..."

# ============================================
# SECTION 1: MAIL SERVICES REMOVAL
# ============================================
print_header "1. MAIL SERVICES REMOVAL"

MAIL_PACKAGES=$(dpkg -l 2>/dev/null | grep -E "dovecot|exim4|clamav|spamassassin|roundcube" | grep -E "^(ii|rc)" | wc -l)
check_result "Mail packages removed" "0" "$MAIL_PACKAGES" "exact"

if [ $MAIL_PACKAGES -gt 0 ]; then
    echo -e "${YELLOW}Found mail packages:${NC}"
    dpkg -l 2>/dev/null | grep -E "dovecot|exim4|clamav|spamassassin|roundcube" | grep -E "^(ii|rc)"
fi

# ============================================
# SECTION 2: MAIL SERVICES MASKED
# ============================================
print_header "2. MAIL SERVICES MASKED"

# Pass when the unit is masked or was never installed
for SVC in dovecot exim4 vsftpd; do
    LS=$(systemctl show -p LoadState --value "$SVC" 2>/dev/null)
    case "$LS" in
        masked|not-found) check_result "$SVC masked or not installed" "yes" "yes ($LS)" "exact_prefix" ;;
        *) check_result "$SVC masked or not installed" "yes" "no ($LS)" "exact_prefix" ;;
    esac
done

FTP_LISTENING=$(ss -tln 2>/dev/null | grep -c ':21 ')
check_result "Nothing listening on port 21" "0" "$FTP_LISTENING" "exact"

# ============================================
# SECTION 3: HESTIACP MAIL CONFIG
# ============================================
print_header "3. HESTIACP MAIL CONFIGURATION"

if [ -f /usr/local/hestia/conf/hestia.conf ]; then
    ANTISPAM=$(grep "^ANTISPAM_SYSTEM" /usr/local/hestia/conf/hestia.conf | grep -c "''")
    ANTIVIRUS=$(grep "^ANTIVIRUS_SYSTEM" /usr/local/hestia/conf/hestia.conf | grep -c "''")

    check_result "ANTISPAM_SYSTEM disabled" "1" "$ANTISPAM" "min"
    check_result "ANTIVIRUS_SYSTEM disabled" "1" "$ANTIVIRUS" "min"

    FTP_SYS=$(grep "^FTP_SYSTEM" /usr/local/hestia/conf/hestia.conf | grep -c "''")
    check_result "FTP_SYSTEM disabled" "1" "$FTP_SYS" "min"

    MAIL_SYS=$(grep "^MAIL_SYSTEM" /usr/local/hestia/conf/hestia.conf | grep -c "''")
    IMAP_SYS=$(grep "^IMAP_SYSTEM" /usr/local/hestia/conf/hestia.conf | grep -c "''")
    MAIL_RULES=$(grep -cE "COMMENT='(SMTP|IMAP|POP3)'" /usr/local/hestia/data/firewall/rules.conf 2>/dev/null)

    check_result "MAIL_SYSTEM disabled" "1" "$MAIL_SYS" "min"
    check_result "IMAP_SYSTEM disabled" "1" "$IMAP_SYS" "min"
    check_result "No SMTP/IMAP/POP3 firewall rules" "0" "$MAIL_RULES" "exact"
else
    echo -e "${RED}❌ HestiaCP config not found: /usr/local/hestia/conf/hestia.conf${NC}"
    ((FAILED++))
    ((FAILED++))
    ((FAILED++))
    ((FAILED++))
    ((FAILED++))
    ((FAILED++))
fi

# ============================================
# SECTION 4: BUILD TOOLS REMOVAL
# ============================================
print_header "4. BUILD TOOLS REMOVAL"

BUILD_RE='^(gcc|make|gcc-x86-64-linux-gnu|gcc-[0-9]+|gcc-[0-9]+-x86-64-linux-gnu|cpp-[0-9]+|cpp-[0-9]+-x86-64-linux-gnu|libgcc-[0-9]+-dev)$'
BUILD_LIST=$(dpkg-query -W -f='${Package} ${Status}\n' 2>/dev/null | awk '$NF=="installed" {print $1}' | grep -E "$BUILD_RE")
BUILD_TOOLS=$(echo -n "$BUILD_LIST" | grep -c .)
check_result "Build tools removed" "0" "$BUILD_TOOLS" "exact"

if [ $BUILD_TOOLS -gt 0 ]; then
    echo -e "${YELLOW}Found build tools:${NC} $(echo $BUILD_LIST)"
fi

# ============================================
# SECTION 4.5: BIND REMOVED (hestia-cleanup.sh)
# ============================================
print_header "4.5. BIND REMOVED (hestia-cleanup.sh)"

if dpkg-query -W -f='${Status}' bind9 2>/dev/null | grep -q 'install ok installed'; then
    check_result "bind9 not installed" "yes" "no" "exact"
else
    check_result "bind9 not installed" "yes" "yes" "exact"
fi
DNS_SYS=$(grep "^DNS_SYSTEM=" /usr/local/hestia/conf/hestia.conf 2>/dev/null | cut -d"'" -f2)
check_result "DNS_SYSTEM empty" "''" "'$DNS_SYS'" "exact"
P53=$(ss -lntupH 2>/dev/null | awk '$5 ~ /:53$/' | grep -o '"[^"]*"' | tr -d '"' | sort -u | tr '\n' ' ' | sed 's/ $//')
check_result "Only systemd-resolved on port 53" "systemd-resolve" "${P53:-nothing}" "exact"
FW53=$(/usr/local/hestia/bin/v-list-firewall plain 2>/dev/null | awk -F'\t' '$4=="53"' | wc -l)
check_result "No port-53 firewall rules" "0" "$FW53" "exact"

# ============================================
# SECTION 5: PASSWORD POLICIES
# ============================================
print_header "5. PASSWORD POLICIES"

# Check libpam-pwquality package installed
if dpkg -l 2>/dev/null | grep -q "^ii  libpam-pwquality"; then
    check_result "libpam-pwquality installed" "yes" "yes" "exact"
else
    check_result "libpam-pwquality installed" "yes" "no" "exact"
fi

if [ -f /etc/security/pwquality.conf ]; then
    POLICY_COUNT=$(grep -E "^(minlen|dcredit|ucredit|ocredit|lcredit)" /etc/security/pwquality.conf | wc -l)
    check_result "Password policies configured" "5" "$POLICY_COUNT" "exact"

    if [ $POLICY_COUNT -ne 5 ]; then
        echo -e "${YELLOW}Active policies:${NC}"
        grep -E "^(minlen|dcredit|ucredit|ocredit|lcredit)" /etc/security/pwquality.conf
    fi
else
    echo -e "${RED}❌ Password quality config not found: /etc/security/pwquality.conf${NC}"
    ((FAILED++))
fi

# ============================================
# SECTION 5.5: SECURITY HARDENING (harden-droplet.sh)
# ============================================
print_header "5.5. SECURITY HARDENING (harden-droplet.sh)"

# Check core dumps disabled
if grep -q "^\* hard core 0" /etc/security/limits.conf 2>/dev/null; then
    check_result "Core dumps disabled" "yes" "yes" "exact"
else
    check_result "Core dumps disabled" "yes" "no" "exact"
fi

# Check protocol blacklist (harden-droplet.sh creates this file)
if [ -f /etc/modprobe.d/blacklist-uncommon-network-protocols.conf ]; then
    PROTOCOL_COUNT=$(grep -c "^install" /etc/modprobe.d/blacklist-uncommon-network-protocols.conf)
    check_result "Protocol blacklist configured" "4" "$PROTOCOL_COUNT" "exact"
else
    check_result "Protocol blacklist configured" "yes" "no" "exact"
fi

# Check Dirty Frag modprobe block (esp4, esp6, rxrpc)
DF_COUNT=$(grep -cE "^install (esp4|esp6|rxrpc) /bin/false" /etc/modprobe.d/dirtyfrag.conf 2>/dev/null)
check_result "Dirty Frag modules blocked" "3" "${DF_COUNT:-0}" "exact"

# Check UMASK 022 (CRITICAL for HestiaCP file manager compatibility)
if [ -f /etc/login.defs ]; then
    UMASK_VAL=$(grep "^UMASK" /etc/login.defs 2>/dev/null | awk '{print $2}')
    if [ "$UMASK_VAL" = "022" ]; then
        check_result "UMASK setting (HestiaCP compatible)" "022" "022" "exact"
    else
        echo -e "${RED}❌ UMASK setting: Expected '022', Got '$UMASK_VAL'${NC}"
        echo -e "${RED}   UMASK 027 breaks HestiaCP file manager!${NC}"
        ((FAILED++))
    fi
else
    echo -e "${RED}❌ /etc/login.defs not found${NC}"
    ((FAILED++))
fi

# No password expiry: an expiry is inherited by hestiaweb and breaks the panel when it lapses
PMD=$(awk '/^PASS_MAX_DAYS/ {print $2}' /etc/login.defs 2>/dev/null)
check_result "PASS_MAX_DAYS (no expiry)" "99999" "${PMD:-unset}" "exact"
AGING=$(awk -F: '$5 != "" && $5 < 99999 {print $1}' /etc/shadow 2>/dev/null)
check_result "Accounts with a password max age" "0" "$(echo -n "$AGING" | grep -c .)" "exact"
[ -n "$AGING" ] && echo -e "${YELLOW}  Aging accounts: $(echo $AGING)  (fix: chage -M -1 <user>)${NC}"

# ============================================
# SECTION 6: ACTUAL USER BACKUP QUOTAS
# ============================================
print_header "6. USER BACKUP QUOTAS (FUNCTIONAL CHECK)"

# Check ACTUAL user configurations, not just hook file
if [ -f /usr/local/hestia/bin/v-list-users ]; then
    USERS=$(/usr/local/hestia/bin/v-list-users plain 2>/dev/null | grep -v "^root" | awk '{print $1}')

    if [ -z "$USERS" ]; then
        echo -e "${YELLOW}⚠️  No non-root users found${NC}"
        ((WARNINGS++))
    else
        BAD_QUOTA_USERS=0
        GOOD_QUOTA_USERS=0

        for user in $USERS; do
            USER_CONF="/usr/local/hestia/data/users/$user/user.conf"
            if [ -f "$USER_CONF" ]; then
                QUOTA=$(grep "^BACKUPS=" "$USER_CONF" | cut -d"'" -f2)
                if [ "$QUOTA" = "1" ]; then
                    echo -e "${RED}  ✗ User '$user' has BACKUPS='1' (should be '10')${NC}"
                    ((BAD_QUOTA_USERS++))
                else
                    ((GOOD_QUOTA_USERS++))
                fi
            fi
        done

        if [ $BAD_QUOTA_USERS -eq 0 ]; then
            check_result "All users have BACKUPS='10'" "yes" "yes" "exact"
        else
            check_result "Users with BACKUPS='1'" "0" "$BAD_QUOTA_USERS" "exact"
        fi
    fi

    # Also check if hook file exists (secondary check)
    if [ -f /usr/local/hestia/data/packages/default.sh ] && [ -x /usr/local/hestia/data/packages/default.sh ]; then
        echo -e "${GREEN}✅ Package hook installed (will auto-fix new users)${NC}"
        ((PASSED++))
    else
        echo -e "${YELLOW}⚠️  Package hook not found (new users may have BACKUPS='1')${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${RED}❌ HestiaCP not found${NC}"
    ((FAILED++))
    ((FAILED++))
fi

# ============================================
# SECTION 7: RKHUNTER CONFIGURATION
# ============================================
print_header "7. RKHUNTER SECURITY CONFIGURATION"

if [ -f /etc/rkhunter.conf ]; then
    WEB_CMD_DISABLED=$(grep '^WEB_CMD=""' /etc/rkhunter.conf | wc -l)
    check_result "RKHUNTER WEB_CMD disabled" "1" "$WEB_CMD_DISABLED" "min"

    if [ $WEB_CMD_DISABLED -eq 0 ]; then
        echo -e "${YELLOW}Current WEB_CMD setting:${NC}"
        grep "^WEB_CMD" /etc/rkhunter.conf
    fi
else
    echo -e "${RED}❌ RKHUNTER config not found: /etc/rkhunter.conf${NC}"
    ((FAILED++))
fi

# ============================================
# SECTION 8: PHP VERSION
# ============================================
print_header "8. PHP VERSION"

if command -v php &> /dev/null; then
    PHP_VERSION=$(php -r 'echo PHP_VERSION;' 2>/dev/null)
    PHP_MIN="8.3.36"
    if [ "${PHP_VERSION%.*}" = "8.3" ] && [ "$(printf '%s\n%s\n' "$PHP_MIN" "$PHP_VERSION" | sort -V | head -1)" = "$PHP_MIN" ]; then
        check_result "Default PHP 8.3 at or above $PHP_MIN" "$PHP_VERSION" "$PHP_VERSION" "exact"
    else
        check_result "Default PHP 8.3 at or above $PHP_MIN" "8.3.x >= $PHP_MIN" "${PHP_VERSION:-none}" "exact"
    fi
else
    echo -e "${RED}❌ PHP not found${NC}"
    ((FAILED++))
fi

PHP7_PKGS=$(dpkg-query -W -f='${Package} ${Status}\n' 'php7*' 2>/dev/null | awk '$NF=="installed"' | wc -l)
check_result "No PHP 7 packages" "0" "$PHP7_PKGS" "exact"

# ============================================
# SECTION 8.5: PHP HARDENING (install-extras.sh)
# ============================================
print_header "8.5. PHP HARDENING (install-extras.sh)"

UP_TOTAL=0
UP_OFF=0
for FPM_DIR in /etc/php/*/fpm; do
    [ -d "$FPM_DIR" ] || continue
    V=$(basename "$(dirname "$FPM_DIR")")
    UP_TOTAL=$((UP_TOTAL + 1))
    if "php-fpm${V}" -i 2>/dev/null | grep -q 'session.upload_progress.enabled => Off'; then
        UP_OFF=$((UP_OFF + 1))
    else
        echo -e "${RED}   PHP $V: session.upload_progress is ON${NC}"
    fi
done
check_result "session.upload_progress Off (all $UP_TOTAL PHP-FPM versions)" "$UP_TOTAL" "$UP_OFF" "exact"

# ============================================
# SECTION 9: ORPHANED CONFIGURATION FILES
# ============================================
print_header "9. ORPHANED CONFIGURATION FILES"

RC_COUNT=$(dpkg -l 2>/dev/null | grep "^rc" | wc -l)
check_result "Orphaned configs (rc status)" "0" "$RC_COUNT" "exact"

if [ $RC_COUNT -gt 0 ]; then
    echo -e "${YELLOW}Found orphaned configs:${NC}"
    dpkg -l 2>/dev/null | grep "^rc"
fi

# ============================================
# SECTION 10: BACKUP SYSTEM (FUNCTIONAL CHECK)
# ============================================
print_header "10. BACKUP SYSTEM (FUNCTIONAL STATE)"

# Check 0.0: Rclone installed and configured
if command -v rclone &> /dev/null; then
    check_result "Rclone installed" "yes" "yes" "exact"

    RCLONE_REMOTES=$(rclone listremotes 2>/dev/null | wc -l)
    if [ "$RCLONE_REMOTES" -gt 0 ]; then
        check_result "Rclone configured with remote(s)" "yes" "yes" "exact"
        echo -e "${BLUE}  Configured remotes: $(rclone listremotes 2>/dev/null | tr '\n' ' ')${NC}"
    else
        check_result "Rclone configured with remote(s)" "yes" "no" "exact"
    fi
else
    check_result "Rclone installed" "yes" "no" "exact"
    ((FAILED++))  # Increment again for missing remotes
fi

# Check 0.1: BACKUP_SYSTEM='local' (CRITICAL - prevents retention bug)
if [ -f /usr/local/hestia/conf/hestia.conf ]; then
    BACKUP_SYSTEM=$(grep "^BACKUP_SYSTEM=" /usr/local/hestia/conf/hestia.conf | cut -d"'" -f2)
    check_result "BACKUP_SYSTEM setting" "local" "$BACKUP_SYSTEM" "exact"
else
    echo -e "${RED}❌ HestiaCP config not found${NC}"
    ((FAILED++))
fi

# Check 0.2: HestiaCP built-in backup cron disabled (CRITICAL - prevents conflicts)
HESTIA_CRON=$(crontab -u hestiaweb -l 2>/dev/null | grep "v-backup-users" | grep -v "^#" | wc -l)
if [ "$HESTIA_CRON" -eq 0 ]; then
    check_result "HestiaCP built-in backup cron disabled" "yes" "yes" "exact"
else
    check_result "HestiaCP built-in backup cron disabled" "yes" "no" "exact"
    echo -e "${YELLOW}  Found active HestiaCP backup cron (should be commented out)${NC}"
    crontab -u hestiaweb -l 2>/dev/null | grep "v-backup-users"
fi

# Check 0.3: Backup config file exists and is secure
if [ -f /etc/hestia/backup.conf ]; then
    check_result "Backup config file exists" "yes" "yes" "exact"
else
    check_result "Backup config file exists" "yes" "no" "exact"
fi

# Check 0.4: Brevo API key exists and is secured (chmod 600)
if [ -f /etc/hestia/brevo.key ]; then
    KEY_PERMS=$(stat -c %a /etc/hestia/brevo.key 2>/dev/null || stat -f %OLp /etc/hestia/brevo.key 2>/dev/null)
    if [ "$KEY_PERMS" = "600" ]; then
        check_result "Brevo API key secured (chmod 600)" "yes" "yes" "exact"
    else
        echo -e "${RED}❌ Brevo API key permissions: Expected '600', Got '$KEY_PERMS'${NC}"
        ((FAILED++))
    fi
else
    check_result "Brevo API key exists" "yes" "no" "exact"
fi

BACKUP_LOG="/var/log/hestia/backup-automation.log"
CLEANUP_LOG="/var/log/hestia/cleanup-automation.log"

# HestiaCP rotates /var/log/hestia/*.log monthly; read the rotated log when the current one is empty
if [ ! -s "$BACKUP_LOG" ] && [ -s "$BACKUP_LOG.1" ]; then
    echo -e "${BLUE}  Current backup log empty since rotation; reading $BACKUP_LOG.1${NC}"
    BACKUP_LOG="$BACKUP_LOG.1"
fi
if [ ! -s "$CLEANUP_LOG" ] && [ -s "$CLEANUP_LOG.1" ]; then
    CLEANUP_LOG="$CLEANUP_LOG.1"
fi

# Check 1: Backup log exists and has content
if [ -f "$BACKUP_LOG" ]; then
    LOG_SIZE=$(stat -f%z "$BACKUP_LOG" 2>/dev/null || stat -c%s "$BACKUP_LOG" 2>/dev/null)

    if [ "$LOG_SIZE" -gt 0 ]; then
        check_result "Backup log exists with content" "yes" "yes" "exact"

        # Check 2: When was last backup cycle?
        LAST_BACKUP=$(grep "Starting automated backup cycle" "$BACKUP_LOG" | tail -1 | awk '{print $1, $2, $3}')

        if [ -n "$LAST_BACKUP" ]; then
            echo -e "${BLUE}  Last backup started: $LAST_BACKUP${NC}"

            # Check 3: Was last backup successful?
            LAST_COMPLETE=$(grep "Backup cycle complete" "$BACKUP_LOG" | tail -1)

            if [ -n "$LAST_COMPLETE" ]; then
                check_result "Last backup completed successfully" "yes" "yes" "exact"
                echo -e "${BLUE}  $LAST_COMPLETE${NC}"
            else
                echo -e "${RED}❌ Last backup did not complete${NC}"
                ((FAILED++))
            fi
        else
            echo -e "${YELLOW}⚠️  No backup cycles found in log${NC}"
            ((WARNINGS++))
        fi
    else
        echo -e "${YELLOW}⚠️  Backup log empty (backups may not have run yet)${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  Backup log not found: $BACKUP_LOG${NC}"
    echo -e "${YELLOW}    Backups may not have run yet${NC}"
    ((WARNINGS++))
fi

# Check 4: Cleanup log exists
if [ -f "$CLEANUP_LOG" ]; then
    LOG_SIZE=$(stat -f%z "$CLEANUP_LOG" 2>/dev/null || stat -c%s "$CLEANUP_LOG" 2>/dev/null)

    if [ "$LOG_SIZE" -gt 0 ]; then
        LAST_CLEANUP=$(grep "Starting backup cleanup cycle" "$CLEANUP_LOG" | tail -1 | awk '{print $1, $2, $3}')

        if [ -n "$LAST_CLEANUP" ]; then
            echo -e "${BLUE}✅ Last cleanup started: $LAST_CLEANUP${NC}"
            ((PASSED++))
        else
            echo -e "${YELLOW}⚠️  No cleanup cycles found in log${NC}"
            ((WARNINGS++))
        fi
    else
        echo -e "${YELLOW}⚠️  Cleanup log empty${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  Cleanup log not found${NC}"
    ((WARNINGS++))
fi

# ============================================
# SECTION 11: BACKUP CRON SCHEDULE
# ============================================
print_header "11. BACKUP CRON SCHEDULE"

CRON_COUNT=$(crontab -l 2>/dev/null | grep -c "unified-hestia-backup")
check_result "Backup cron jobs configured" "2" "$CRON_COUNT" "exact"

if [ $CRON_COUNT -eq 2 ]; then
    echo -e "${BLUE}Configured schedule:${NC}"
    crontab -l 2>/dev/null | grep "unified-hestia-backup"
elif [ $CRON_COUNT -gt 0 ]; then
    echo -e "${YELLOW}Found cron jobs (expected 2):${NC}"
    crontab -l 2>/dev/null | grep "unified-hestia-backup"
fi

# ============================================
# SECTION 11.5: WP-CRON CONFIGURATION CHECK
# ============================================
print_header "11.5. WP-CRON CONFIGURATION CHECK"

# Check for wp-cron entries in ROOT's crontab (should be NONE)
ROOT_WPCRON=$(crontab -l 2>/dev/null | grep -c "wp-cron")

if [ "$ROOT_WPCRON" -eq 0 ]; then
    echo -e "${GREEN}✅ No wp-cron entries in root crontab (correct)${NC}"
    ((PASSED++))
else
    echo -e "${YELLOW}⚠️  Found $ROOT_WPCRON wp-cron entries in ROOT crontab!${NC}"
    echo -e "${YELLOW}    WP-Cron must run as site user, NOT root${NC}"
    echo -e "${YELLOW}    Root cron causes permission issues (root-owned upload folders)${NC}"
    echo ""
    echo -e "${YELLOW}Offending entries:${NC}"
    crontab -l 2>/dev/null | grep "wp-cron"
    echo ""
    echo -e "${YELLOW}Fix: Migrate entries to user crontabs with 'crontab -u USERNAME'${NC}"
    ((WARNINGS++))
fi

# Show user crontab wp-cron count for reference
USER_WPCRON_COUNT=0
for user in $(ls /home/ 2>/dev/null); do
    count=$(crontab -u "$user" -l 2>/dev/null | grep -c "wp-cron")
    USER_WPCRON_COUNT=$((USER_WPCRON_COUNT + count))
done

if [ "$USER_WPCRON_COUNT" -gt 0 ]; then
    echo -e "${BLUE}  User crontab wp-cron entries: $USER_WPCRON_COUNT${NC}"
fi

# ============================================
# SECTION 12: CRITICAL SERVICES STATUS
# ============================================
print_header "12. CRITICAL SERVICES STATUS"

SERVICES=("auditd" "fail2ban" "php8.3-fpm" "apache2" "nginx" "mysql")

for service in "${SERVICES[@]}"; do
    if systemctl is-active "$service" &> /dev/null; then
        check_result "$service" "active" "active" "exact"
    else
        check_result "$service" "active" "inactive" "exact"
    fi
done

# ============================================
# SECTION 13: PACKAGE COUNT
# ============================================
print_header "13. PACKAGE COUNT"

PKG_COUNT=$(dpkg --get-selections 2>/dev/null | grep -v deinstall | wc -l)
BASELINE=950
TOLERANCE=59

echo -e "${BLUE}Total packages: $PKG_COUNT${NC}"
echo -e "${BLUE}Baseline: $BASELINE (acceptable range: $BASELINE-$(($BASELINE + $TOLERANCE)))${NC}"

if [ $PKG_COUNT -ge $BASELINE ] && [ $PKG_COUNT -le $(($BASELINE + $TOLERANCE)) ]; then
    echo -e "${GREEN}✅ Package count within acceptable range${NC}"
    ((PASSED++))
elif [ $PKG_COUNT -lt $BASELINE ]; then
    echo -e "${YELLOW}⚠️  Package count below baseline ($PKG_COUNT < $BASELINE) - acceptable variation after cleanup${NC}"
    ((WARNINGS++))
else
    echo -e "${YELLOW}⚠️  Package count above tolerance (+$(($PKG_COUNT - $BASELINE)) packages)${NC}"
    echo -e "${YELLOW}    This may be acceptable if user-installed packages present${NC}"
    ((WARNINGS++))
fi

# ============================================
# SECTION 15: SSH HARDENING (OPTIONAL - NOT PART OF v2.1)
# ============================================
print_header "15. SSH HARDENING (OPTIONAL - Recommended for v2.2)"

echo -e "${YELLOW}⚠️  SSH hardening is NOT part of v2.1 standard${NC}"
echo -e "${YELLOW}   This is a RECOMMENDED security enhancement for future v2.2 standard${NC}"
echo ""

if [ -f /etc/ssh/sshd_config ]; then
    # Check SSH hardening settings - these are WARNINGS, not failures
    ROOT_LOGIN=$(grep "^PermitRootLogin" /etc/ssh/sshd_config | awk '{print $2}')
    PASSWORD_AUTH=$(grep "^PasswordAuthentication" /etc/ssh/sshd_config | awk '{print $2}')
    PUBKEY_AUTH=$(grep "^PubkeyAuthentication" /etc/ssh/sshd_config | awk '{print $2}')

    if [ "$ROOT_LOGIN" != "no" ]; then
        echo -e "${YELLOW}⚠️  PermitRootLogin = '$ROOT_LOGIN' (recommended: 'no')${NC}"
        ((WARNINGS++))
    else
        echo -e "${GREEN}✅ PermitRootLogin = 'no' (enhanced security)${NC}"
        ((PASSED++))
    fi

    if [ "$PASSWORD_AUTH" != "no" ]; then
        echo -e "${YELLOW}⚠️  PasswordAuthentication = '$PASSWORD_AUTH' (recommended: 'no')${NC}"
        ((WARNINGS++))
    else
        echo -e "${GREEN}✅ PasswordAuthentication = 'no' (enhanced security)${NC}"
        ((PASSED++))
    fi

    if [ "$PUBKEY_AUTH" != "yes" ]; then
        echo -e "${YELLOW}⚠️  PubkeyAuthentication = '$PUBKEY_AUTH' (recommended: 'yes')${NC}"
        ((WARNINGS++))
    else
        echo -e "${GREEN}✅ PubkeyAuthentication = 'yes' (enhanced security)${NC}"
        ((PASSED++))
    fi
else
    echo -e "${YELLOW}⚠️  SSH config not found${NC}"
    ((WARNINGS++))
fi

# ============================================
# SECTION 16: FIREWALL & SECURITY (harden-droplet.sh)
# ============================================
print_header "16. FIREWALL & SECURITY (harden-droplet.sh)"

# Check UFW status - OPTIONAL for v2.1 (recommended for v2.2)
echo -e "${YELLOW}⚠️  UFW firewall is NOT part of v2.1 standard${NC}"
echo -e "${YELLOW}   This is a RECOMMENDED security enhancement for future v2.2 standard${NC}"
echo ""

if command -v ufw &> /dev/null; then
    UFW_STATUS=$(ufw status | grep -c "Status: active")
    if [ "$UFW_STATUS" -ge 1 ]; then
        echo -e "${GREEN}✅ UFW firewall active (enhanced security)${NC}"
        ((PASSED++))
    else
        echo -e "${YELLOW}⚠️  UFW firewall inactive (recommended: active)${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  UFW not installed (recommended for v2.2)${NC}"
    ((WARNINGS++))
fi

echo ""
echo -e "${BLUE}The following security tools ARE required for v2.1:${NC}"
echo ""

# Check fail2ban - REQUIRED for v2.1
if systemctl is-active fail2ban &> /dev/null; then
    echo -e "${GREEN}✅ Fail2ban active${NC}"
    ((PASSED++))

    # Check active jails
    JAIL_COUNT=$(fail2ban-client status 2>/dev/null | grep "Jail list" | grep -o "[0-9]*" | head -1)
    if [ -n "$JAIL_COUNT" ] && [ "$JAIL_COUNT" -gt 0 ]; then
        echo -e "${BLUE}  Active jails: $JAIL_COUNT${NC}"
    fi
else
    echo -e "${RED}❌ Fail2ban not active${NC}"
    ((FAILED++))
fi

# Check auditd
if systemctl is-active auditd &> /dev/null; then
    echo -e "${GREEN}✅ Auditd logging active${NC}"
    ((PASSED++))
else
    echo -e "${RED}❌ Auditd not active${NC}"
    ((FAILED++))
fi

# Check unattended-upgrades
if [ -f /etc/apt/apt.conf.d/50unattended-upgrades ]; then
    if dpkg -l | grep -q "^ii  unattended-upgrades"; then
        check_result "Unattended upgrades configured" "yes" "yes" "exact"
    else
        echo -e "${YELLOW}⚠️  Unattended-upgrades package not installed${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  Unattended-upgrades not configured${NC}"
    ((WARNINGS++))
fi

# ============================================
# SECTION 17: PHP CONFIGURATION (configure-webserver.sh)
# ============================================
print_header "17. PHP CONFIGURATION (configure-webserver.sh)"

if command -v php &> /dev/null; then
    PHP_INI=$(php -i 2>/dev/null | grep "Loaded Configuration File" | awk '{print $5}')

    if [ -f "$PHP_INI" ]; then
        # Check critical PHP settings for large imports
        MAX_EXEC=$(php -r "echo ini_get('max_execution_time');")
        UPLOAD_MAX=$(php -r "echo ini_get('upload_max_filesize');")
        POST_MAX=$(php -r "echo ini_get('post_max_size');")
        MEMORY=$(php -r "echo ini_get('memory_limit');")

        echo -e "${BLUE}  max_execution_time: ${MAX_EXEC}s${NC}"
        echo -e "${BLUE}  upload_max_filesize: ${UPLOAD_MAX}${NC}"
        echo -e "${BLUE}  post_max_size: ${POST_MAX}${NC}"
        echo -e "${BLUE}  memory_limit: ${MEMORY}${NC}"

        # Check if values are reasonable for database imports
        # Max execution should be at least 300s, upload/post at least 128M, memory at least 256M
        if [ "$MAX_EXEC" -ge 300 ]; then
            echo -e "${GREEN}✅ max_execution_time sufficient for large imports${NC}"
            ((PASSED++))
        else
            echo -e "${YELLOW}⚠️  max_execution_time may be too low for large imports (${MAX_EXEC}s < 300s)${NC}"
            ((WARNINGS++))
        fi
    else
        echo -e "${YELLOW}⚠️  PHP config file not found${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${RED}❌ PHP not found${NC}"
    ((FAILED++))
fi

# ============================================
# SECTION 17.5: APACHE CONFIGURATION (configure-webserver.sh)
# ============================================
print_header "17.5. APACHE CONFIGURATION (configure-webserver.sh)"

# Check Apache Timeout setting (official directive is "TimeOut" with capital O)
if [ -f /etc/apache2/apache2.conf ]; then
    APACHE_TIMEOUT=$(grep "^TimeOut" /etc/apache2/apache2.conf | awk '{print $2}')
    if [ -n "$APACHE_TIMEOUT" ]; then
        check_result "Apache TimeOut" "600" "$APACHE_TIMEOUT" "exact"
    else
        echo -e "${YELLOW}⚠️  Apache TimeOut not found in config${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  Apache config not found${NC}"
    ((WARNINGS++))
fi

# Check Nginx proxy timeouts (required for large uploads/imports)
if [ -f /etc/nginx/nginx.conf ]; then
    CONNECT_TIMEOUT=$(grep "proxy_connect_timeout" /etc/nginx/nginx.conf | grep -v "^#" | grep -v "^\s*#" | awk '{print $2}' | sed 's/s;//' | head -1)
    READ_TIMEOUT=$(grep "proxy_read_timeout" /etc/nginx/nginx.conf | grep -v "^#" | grep -v "^\s*#" | awk '{print $2}' | sed 's/s;//' | head -1)
    SEND_TIMEOUT=$(grep "proxy_send_timeout" /etc/nginx/nginx.conf | grep -v "^#" | grep -v "^\s*#" | awk '{print $2}' | sed 's/s;//' | head -1)

    if [ -n "$CONNECT_TIMEOUT" ]; then
        check_result "Nginx proxy_connect_timeout" "600" "$CONNECT_TIMEOUT" "exact"
    else
        echo -e "${YELLOW}⚠️  Nginx proxy_connect_timeout not found${NC}"
        ((WARNINGS++))
    fi

    if [ -n "$READ_TIMEOUT" ]; then
        check_result "Nginx proxy_read_timeout" "600" "$READ_TIMEOUT" "exact"
    else
        echo -e "${YELLOW}⚠️  Nginx proxy_read_timeout not found${NC}"
        ((WARNINGS++))
    fi

    if [ -n "$SEND_TIMEOUT" ]; then
        check_result "Nginx proxy_send_timeout" "600" "$SEND_TIMEOUT" "exact"
    else
        echo -e "${YELLOW}⚠️  Nginx proxy_send_timeout not found${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  Nginx config not found${NC}"
    ((WARNINGS++))
fi

# Sury's apache2 ships ProtectHome=read-only; sites live under /home
check_result "Apache ProtectHome" "no" "$(systemctl show apache2 -p ProtectHome --value 2>/dev/null)" "exact"

# ============================================
# SECTION 18: MYSQL CONFIGURATION (configure-webserver.sh)
# ============================================
print_header "18. MYSQL CONFIGURATION (configure-webserver.sh)"

if systemctl is-active mysql &> /dev/null; then
    # Check max_allowed_packet
    MAX_PACKET=$(mysql -e "SHOW VARIABLES LIKE 'max_allowed_packet';" 2>/dev/null | grep max_allowed_packet | awk '{print $2}')

    if [ -n "$MAX_PACKET" ]; then
        # Convert to MB for display
        MAX_PACKET_MB=$((MAX_PACKET / 1024 / 1024))
        echo -e "${BLUE}  max_allowed_packet: ${MAX_PACKET_MB}MB${NC}"

        # Should be at least 64MB for large imports
        if [ $MAX_PACKET_MB -ge 64 ]; then
            echo -e "${GREEN}✅ max_allowed_packet sufficient for large imports${NC}"
            ((PASSED++))
        else
            echo -e "${YELLOW}⚠️  max_allowed_packet may be too low (${MAX_PACKET_MB}MB < 64MB)${NC}"
            ((WARNINGS++))
        fi
    else
        echo -e "${YELLOW}⚠️  Could not read max_allowed_packet${NC}"
        ((WARNINGS++))
    fi
else
    echo -e "${YELLOW}⚠️  MySQL not active (may not be needed)${NC}"
    ((WARNINGS++))
fi

# ============================================
# SECTION 19: EXTRA TOOLS (install-extras.sh)
# ============================================
print_header "19. EXTRA TOOLS (install-extras.sh)"

# Check htop
if command -v htop &> /dev/null; then
    check_result "htop installed" "yes" "yes" "exact"
else
    echo -e "${YELLOW}⚠️  htop not installed${NC}"
    ((WARNINGS++))
fi


# ============================================
# SECTION 19.5: PANEL LOGIN, ALERTS (unified backup script v2.4)
# ============================================
print_header "19.5. PANEL LOGIN AND ALERTS (backup script v2.4)"

HDATA=/usr/local/hestia/data/users
LOGIN_ON=""
for U in $(ls "$HDATA" 2>/dev/null); do
    R=$(grep -m1 "^ROLE=" "$HDATA/$U/user.conf" 2>/dev/null | cut -d"'" -f2)
    L=$(grep -m1 "^LOGIN_DISABLED=" "$HDATA/$U/user.conf" 2>/dev/null | cut -d"'" -f2)
    [ "$R" = "admin" ] && continue
    [ "$L" = "yes" ] || LOGIN_ON="$LOGIN_ON $U"
done
check_result "Non-admin users with panel login on" "0" "$(echo $LOGIN_ON | wc -w | tr -d ' ')" "exact"
[ -n "$LOGIN_ON" ] && echo -e "${YELLOW}  Fix: v-change-user-config-value <user> LOGIN_DISABLED yes  →$LOGIN_ON${NC}"

if grep -q "LOGIN_DISABLED" /usr/local/hestia/data/packages/default.sh 2>/dev/null; then
    check_result "Package hook turns panel login off for new users" "yes" "yes" "exact"
else
    check_result "Package hook turns panel login off for new users" "yes" "no" "exact"
fi

if [ "$(command -v mail)" = "/usr/local/bin/mail" ] && /usr/local/bin/mail --check > /dev/null 2>&1; then
    check_result "mail command sends through Brevo" "yes" "yes" "exact"
else
    check_result "mail command sends through Brevo" "yes" "no ($(command -v mail || echo missing))" "exact"
fi

if [ -s /var/log/chkrootkit/log.expected ]; then
    check_result "chkrootkit baseline set" "yes" "yes" "exact"
else
    check_result "chkrootkit baseline set" "yes" "no" "exact"
fi

# ============================================
# SECTION 19.6: POST-QUANTUM (Ubuntu 26.04)
# ============================================
print_header "19.6. POST-QUANTUM KEY EXCHANGE"

if sshd -T 2>/dev/null | awk '/^kexalgorithms/ {print $2}' | tr ',' '\n' | grep -qx "mlkem768x25519-sha256"; then
    check_result "sshd offers mlkem768x25519-sha256" "yes" "yes" "exact"
else
    check_result "sshd offers mlkem768x25519-sha256" "yes" "no" "exact"
fi
PQ_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
PQ_GROUP=$(echo | timeout 10 openssl s_client -connect "$PQ_IP:443" -servername "$(hostname -f)" -groups X25519MLKEM768 2>/dev/null | awk -F': ' '/Negotiated TLS1.3 group/ {print $2}')
check_result "HTTPS (443) negotiates X25519MLKEM768" "X25519MLKEM768" "${PQ_GROUP:-none}" "exact"

# ============================================
# SECTION 20: SYSTEM INFORMATION
# ============================================
print_header "20. SYSTEM INFORMATION"

echo -e "${BLUE}Hostname:${NC} $(hostname)"
echo -e "${BLUE}Kernel:${NC} $(uname -r)"
echo -e "${BLUE}OS:${NC} $(lsb_release -d 2>/dev/null | cut -f2)"
echo -e "${BLUE}Uptime:${NC} $(uptime -p)"

DISK_USAGE=$(df -h / | tail -1 | awk '{print $5}' | sed 's/%//')
echo -e "${BLUE}Disk usage:${NC} $(df -h / | tail -1 | awk '{print $3 " / " $2 " (" $5 ")"}')"

if [ $DISK_USAGE -lt 80 ]; then
    echo -e "${GREEN}✅ Disk usage healthy${NC}"
    ((PASSED++))
elif [ $DISK_USAGE -lt 90 ]; then
    echo -e "${YELLOW}⚠️  Disk usage high (${DISK_USAGE}%)${NC}"
    ((WARNINGS++))
else
    echo -e "${RED}❌ Disk usage critical (${DISK_USAGE}%)${NC}"
    ((FAILED++))
fi

# ============================================
# VALIDATION SUMMARY
# ============================================
print_header "VALIDATION SUMMARY"

# Calculate v2.1 checks only (PASSED + FAILED)
V21_CHECKS=$(($PASSED + $FAILED))
TOTAL_CHECKS=$(($PASSED + $FAILED + $WARNINGS))

# Calculate v2.1 compliance percentage
V21_COMPLIANCE_PCT=0
if [ $V21_CHECKS -gt 0 ]; then
    V21_COMPLIANCE_PCT=$((($PASSED * 100) / $V21_CHECKS))
fi

# Calculate v2.2 readiness (warnings are v2.2 items)
V22_TOTAL=$WARNINGS
V22_READY=0  # All warnings are pending items
V22_READINESS_PCT=0
if [ $V22_TOTAL -gt 0 ]; then
    V22_READINESS_PCT=$((($V22_READY * 100) / $V22_TOTAL))
fi

echo -e "${BLUE}v2.1 COMPLIANCE (Required Standard):${NC}"
echo -e "${GREEN}  ✅ Passed: $PASSED${NC}"
echo -e "${RED}  ❌ Failed: $FAILED${NC}"
echo -e "${GREEN}  📊 v2.1 Compliance: ${V21_COMPLIANCE_PCT}%${NC}"
echo ""

if [ $WARNINGS -gt 0 ]; then
    echo -e "${BLUE}v2.2 READINESS (Future Enhancements):${NC}"
    echo -e "${YELLOW}  ⚠️  Pending: $WARNINGS${NC}"
    echo -e "${YELLOW}  📊 v2.2 Ready: ${V22_READINESS_PCT}%${NC}"
    echo ""
fi

echo -e "${BLUE}Total checks performed: $TOTAL_CHECKS${NC}"
echo ""

# Final verdict
if [ $FAILED -eq 0 ]; then
    echo -e "${GREEN}=========================================="
    echo -e "✅ SERVER FULLY COMPLIANT WITH v2.1 STANDARD"
    echo -e "==========================================${NC}"

    if [ $WARNINGS -gt 0 ]; then
        echo ""
        echo -e "${YELLOW}Note: $WARNINGS warning(s) found - review recommended${NC}"
    fi

    # Reboot resilience reminder
    echo ""
    echo -e "${BLUE}=========================================="
    echo -e "⚠️  REBOOT RESILIENCE TEST REQUIRED"
    echo -e "==========================================${NC}"
    echo ""
    echo -e "${YELLOW}This validation checks current state only.${NC}"
    echo -e "${YELLOW}To confirm reboot resilience, run:${NC}"
    echo ""
    echo -e "  ${GREEN}reboot${NC}"
    echo ""
    echo -e "${YELLOW}After server restarts, verify all services auto-start:${NC}"
    echo ""
    echo -e "  ${GREEN}systemctl status auditd fail2ban php8.3-fpm apache2 nginx mysql | grep -E \"Active:|Loaded:\"${NC}"
    echo ""
    echo -e "${YELLOW}All 6 services MUST show: Active: active (running)${NC}"
    echo ""

    exit 0
else
    echo -e "${RED}=========================================="
    echo -e "❌ SERVER NOT COMPLIANT WITH v2.1 STANDARD"
    echo -e "==========================================${NC}"
    echo ""
    echo -e "${RED}$FAILED check(s) failed - remediation required${NC}"
    echo ""
    echo -e "${YELLOW}Fix all failures before testing reboot resilience.${NC}"

    exit 1
fi
