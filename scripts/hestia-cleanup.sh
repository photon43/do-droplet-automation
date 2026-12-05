#!/bin/bash

# Post-HestiaCP Cleanup Script v2.1
# Removes unnecessary mail services, Bind and build tools
# Run as root after HestiaCP installation
# Usage: ./hestia-cleanup.sh
#
# v2.1 Changes:
# - Bind check accepts a missing DNS_SYSTEM line as empty. HestiaCP installed with
#   --named no never writes the line, so v2.0 warned "Bind removal may be incomplete"
#   on a box with no Bind at all.
#
# v2.0 Changes:
# - The runbook now installs HestiaCP without Bind, mail and FTP; the mail/FTP
#   steps below still run and are harmless when the packages were never installed
# - Removes Bind (bind9) if it is installed anyway: deletes HestiaCP DNS zones while
#   DNS_SYSTEM is still set (v-delete-dns-domain refuses otherwise), purges bind9,
#   clears DNS_SYSTEM, deletes the port-53 firewall rules one at a time by lookup
#   (HestiaCP renumbers rules after each delete), rebuilds the firewall
# - Build tool removal no longer names gcc-13/cpp-13: purges whatever gcc/cpp
#   version is installed (Ubuntu 26.04 ships a newer one)
#
# v1.9 Changes:
# - Sets MAIL_SYSTEM='' and IMAP_SYSTEM='' (left set, the daily Let's Encrypt cron tried to restart masked dovecot: Error 20)
# - Deletes the SMTP, IMAP and POP3 firewall rules (looked up by comment; HestiaCP renumbers rules after each delete)
#
# v1.8 Changes:
# - Disables FTP: stops, disables and masks vsftpd, sets FTP_SYSTEM='', deletes the FTP firewall rule
# - Previously v1.6 disabled the vsftpd fail2ban jail but left vsftpd running, so FTP brute force went unbanned
# - File access is SFTP over SSH and the HestiaCP file manager, neither of which uses vsftpd
#
# v1.7 Changes:
# - Added backup compression setting (gzip level 9 instead of zst)
# - zst is hard to work with; gzip is universally compatible
#
# v1.6 Changes:
# - Fixed fail2ban configuration after mail service removal
# - Disables exim-iptables, dovecot-iptables, and vsftpd-iptables jails
# - Ensures fail2ban survives reboots after cleanup
#
# v1.5 Changes:
# - Added automatic purge of orphaned configuration files (packages in 'rc' state)
# - Ensures 100% v2.1 compliance without manual intervention
#
# v1.4 Changes:
# - Fixed ANTIVIRUS_SYSTEM config update (append if doesn't exist, not just replace)
#
# v1.3 Changes:
# - Disable ANTISPAM_SYSTEM and ANTIVIRUS_SYSTEM in HestiaCP config (prevents GUI from showing removed services)
#
# v1.2 Changes:
# - Added systemctl mask for dovecot/exim4 (prevents HestiaCP Let's Encrypt cron from restarting them)
#
# v1.1 Changes:
# - Changed apt-get remove to purge for complete removal (no leftover config files)
# - Added systemctl daemon-reload to clean up dead service units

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
LOGFILE="/root/hestia-cleanup-$(date +%Y%m%d-%H%M%S).log"

# Function to log output
log_print() {
    echo -e "$1" | tee -a "$LOGFILE"
}

# Header
log_print "${GREEN}================================================${NC}"
log_print "${GREEN}  Post-HestiaCP Cleanup Script v2.1${NC}"
log_print "${GREEN}================================================${NC}"
log_print ""
log_print "Log file: $LOGFILE"
log_print ""

# Step 0: Disable mail services before removal
log_print "${YELLOW}[0/10] Stopping mail-related services...${NC}"
systemctl stop clamav-daemon 2>/dev/null || true
systemctl stop clamav-freshclam 2>/dev/null || true
systemctl stop exim4 2>/dev/null || true
systemctl stop dovecot 2>/dev/null || true
systemctl stop spamassassin 2>/dev/null || true
systemctl disable clamav-daemon 2>/dev/null || true
systemctl disable clamav-freshclam 2>/dev/null || true
systemctl disable exim4 2>/dev/null || true
systemctl disable dovecot 2>/dev/null || true
systemctl disable spamassassin 2>/dev/null || true
log_print "${GREEN}✓ Mail services stopped and disabled${NC}"

# Mask dovecot and exim4 to prevent HestiaCP Let's Encrypt cron from restarting them
log_print "${YELLOW}Masking dovecot and exim4...${NC}"
systemctl mask dovecot 2>/dev/null || true
systemctl mask exim4 2>/dev/null || true
log_print "${GREEN}✓ Dovecot and Exim4 masked (cannot be started by any command)${NC}"

# Step 1: Remove ClamAV
log_print "${YELLOW}[1/10] Removing ClamAV anti-virus...${NC}"
apt-get purge -y clamav clamav-daemon clamav-freshclam clamav-base libclamav* >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ ClamAV removed${NC}"
else
    log_print "${YELLOW}⚠ ClamAV removal had warnings (might not be installed)${NC}"
fi

# Step 2: Remove Exim
log_print "${YELLOW}[2/10] Removing Exim mail server...${NC}"
apt-get purge -y exim4 exim4-base exim4-config exim4-daemon-light >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ Exim removed${NC}"
else
    log_print "${YELLOW}⚠ Exim removal had warnings (might not be installed)${NC}"
fi

# Step 3: Remove Dovecot
log_print "${YELLOW}[3/10] Removing Dovecot IMAP/POP3 server...${NC}"
apt-get purge -y dovecot-core dovecot-imapd dovecot-pop3d dovecot-lmtpd dovecot-managesieved dovecot-sieve >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ Dovecot removed${NC}"
else
    log_print "${YELLOW}⚠ Dovecot removal had warnings (might not be installed)${NC}"
fi

# Step 4: Remove SpamAssassin
log_print "${YELLOW}[4/10] Removing SpamAssassin...${NC}"
apt-get purge -y spamassassin spamc >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ SpamAssassin removed${NC}"
else
    log_print "${YELLOW}⚠ SpamAssassin removal had warnings (might not be installed)${NC}"
fi

# Step 5: Remove Roundcube webmail
log_print "${YELLOW}[5/10] Removing Roundcube webmail...${NC}"
apt-get purge -y roundcube roundcube-core roundcube-mysql roundcube-plugins >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ Roundcube removed${NC}"
else
    log_print "${YELLOW}⚠ Roundcube removal had warnings (might not be installed)${NC}"
fi

# Step 6: Disable mail systems in HestiaCP config
log_print "${YELLOW}[6/10] Disabling mail systems in HestiaCP config...${NC}"
# Update ANTISPAM_SYSTEM (replace if exists, append if not)
if grep -q "^ANTISPAM_SYSTEM=" /usr/local/hestia/conf/hestia.conf; then
    sed -i "s/^ANTISPAM_SYSTEM=.*/ANTISPAM_SYSTEM=''/g" /usr/local/hestia/conf/hestia.conf >> "$LOGFILE" 2>&1
else
    echo "ANTISPAM_SYSTEM=''" >> /usr/local/hestia/conf/hestia.conf
fi
# Update ANTIVIRUS_SYSTEM (replace if exists, append if not)
if grep -q "^ANTIVIRUS_SYSTEM=" /usr/local/hestia/conf/hestia.conf; then
    sed -i "s/^ANTIVIRUS_SYSTEM=.*/ANTIVIRUS_SYSTEM=''/g" /usr/local/hestia/conf/hestia.conf >> "$LOGFILE" 2>&1
else
    echo "ANTIVIRUS_SYSTEM=''" >> /usr/local/hestia/conf/hestia.conf
fi
# Clear mail and IMAP systems so HestiaCP stops trying to restart them
v-change-sys-config-value MAIL_SYSTEM '' >> "$LOGFILE" 2>&1
v-change-sys-config-value IMAP_SYSTEM '' >> "$LOGFILE" 2>&1
# Delete mail firewall rules; look each up just before deleting (rules renumber after a delete)
for MAIL_RULE_COMMENT in SMTP IMAP POP3; do
    MAIL_RULE=$(grep -oP "RULE='\K[0-9]+(?=.*COMMENT='$MAIL_RULE_COMMENT')" /usr/local/hestia/data/firewall/rules.conf 2>/dev/null | head -1)
    if [ -n "$MAIL_RULE" ]; then
        v-delete-firewall-rule "$MAIL_RULE" >> "$LOGFILE" 2>&1
    fi
done
log_print "${GREEN}✓ HestiaCP mail config disabled${NC}"

# Step 6.4: Disable FTP (vsftpd) - file access is SFTP over SSH
log_print "${YELLOW}[6.4/10] Disabling FTP (vsftpd)...${NC}"
systemctl stop vsftpd 2>/dev/null || true
systemctl disable vsftpd 2>/dev/null || true
systemctl mask vsftpd 2>/dev/null || true
v-change-sys-config-value FTP_SYSTEM '' >> "$LOGFILE" 2>&1
FTP_RULE=$(grep -oP "RULE='\K[0-9]+(?=.*COMMENT='FTP')" /usr/local/hestia/data/firewall/rules.conf 2>/dev/null)
if [ -n "$FTP_RULE" ]; then
    v-delete-firewall-rule "$FTP_RULE" >> "$LOGFILE" 2>&1
fi
if grep -q "^FTP_SYSTEM=''" /usr/local/hestia/conf/hestia.conf && ! ss -tln | grep -q ':21 '; then
    log_print "${GREEN}✓ vsftpd masked, FTP_SYSTEM cleared, FTP firewall rule removed${NC}"
else
    log_print "${YELLOW}⚠ FTP disable may be incomplete - verify manually${NC}"
fi

# Step 6.45: Remove Bind (DNS is Cloudflare's; systemd-resolved handles lookups)
log_print "${YELLOW}[6.45/10] Removing Bind (bind9) if installed...${NC}"
HBIN=/usr/local/hestia/bin
if dpkg-query -W -f='${Status}' bind9 2>/dev/null | grep -q 'install ok installed'; then
    for U in $($HBIN/v-list-users plain | cut -f1); do
        for D in $($HBIN/v-list-dns-domains "$U" plain | cut -f1); do
            $HBIN/v-delete-dns-domain "$U" "$D" no >> "$LOGFILE" 2>&1
        done
    done
    systemctl stop named 2>/dev/null || true
    apt-get purge -y bind9 >> "$LOGFILE" 2>&1
fi
if grep -q "^DNS_SYSTEM='..*'" /usr/local/hestia/conf/hestia.conf; then
    $HBIN/v-change-sys-config-value DNS_SYSTEM '' >> "$LOGFILE" 2>&1
fi
while DNS_RULE=$($HBIN/v-list-firewall plain | awk -F'\t' '$4=="53" && $6=="DNS" {print $1; exit}'); [ -n "$DNS_RULE" ]; do
    $HBIN/v-delete-firewall-rule "$DNS_RULE" >> "$LOGFILE" 2>&1 || break
done
$HBIN/v-update-firewall >> "$LOGFILE" 2>&1
if ! dpkg-query -W -f='${Status}' bind9 2>/dev/null | grep -q 'install ok installed' && ! grep -q "^DNS_SYSTEM='..*'" /usr/local/hestia/conf/hestia.conf && [ -z "$($HBIN/v-list-firewall plain | awk -F'\t' '$4=="53" && $6=="DNS"')" ]; then
    log_print "${GREEN}✓ Bind not installed, DNS_SYSTEM cleared, no port-53 firewall rules${NC}"
else
    log_print "${YELLOW}⚠ Bind removal may be incomplete - verify manually${NC}"
fi

# Step 6.5: Fix fail2ban configuration (disable mail/FTP jails)
log_print "${YELLOW}[6.5/10] Fixing fail2ban configuration...${NC}"
if [ -f /etc/fail2ban/jail.local ]; then
    # Backup current jail.local
    cp /etc/fail2ban/jail.local /etc/fail2ban/jail.local.bak-cleanup >> "$LOGFILE" 2>&1

    # Disable exim-iptables jail
    sed -i '/^\[exim-iptables\]/,/^$/s/^enabled  = true/enabled  = false/' /etc/fail2ban/jail.local >> "$LOGFILE" 2>&1

    # Disable dovecot-iptables jail
    sed -i '/^\[dovecot-iptables\]/,/^$/s/^enabled  = true/enabled  = false/' /etc/fail2ban/jail.local >> "$LOGFILE" 2>&1

    # Disable vsftpd-iptables jail
    sed -i '/^\[vsftpd-iptables\]/,/^$/s/^enabled  = true/enabled  = false/' /etc/fail2ban/jail.local >> "$LOGFILE" 2>&1

    # Restart fail2ban to apply changes
    systemctl restart fail2ban >> "$LOGFILE" 2>&1

    if [ $? -eq 0 ]; then
        log_print "${GREEN}✓ fail2ban configuration fixed and service restarted${NC}"
    else
        log_print "${YELLOW}⚠ fail2ban restart had warnings${NC}"
    fi
else
    log_print "${YELLOW}⚠ /etc/fail2ban/jail.local not found (fail2ban might not be installed)${NC}"
fi

# Step 6.6: Set backup compression to gzip (zst is hard to work with)
log_print "${YELLOW}[6.6/10] Setting backup compression to gzip...${NC}"
v-change-sys-config-value BACKUP_MODE gzip >> "$LOGFILE" 2>&1
v-change-sys-config-value BACKUP_GZIP 9 >> "$LOGFILE" 2>&1
if grep -q "BACKUP_MODE='gzip'" /usr/local/hestia/conf/hestia.conf; then
    log_print "${GREEN}✓ Backup compression set to gzip level 9${NC}"
else
    log_print "${YELLOW}⚠ Backup compression setting may have failed - verify manually${NC}"
fi

# Step 7: Remove build tools (gcc, make) - no longer needed
log_print "${YELLOW}[7/10] Removing build tools (gcc, make)...${NC}"
BUILD_PKGS=$(dpkg-query -W -f='${Package} ${Status}\n' 2>/dev/null | awk '$NF=="installed" {print $1}' | grep -E '^(gcc|make|gcc-x86-64-linux-gnu|gcc-[0-9]+|gcc-[0-9]+-x86-64-linux-gnu|cpp-[0-9]+|cpp-[0-9]+-x86-64-linux-gnu|libgcc-[0-9]+-dev)$')
apt-get purge -y $BUILD_PKGS >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ Build tools removed${NC}"
else
    log_print "${YELLOW}⚠ Build tools removal had warnings${NC}"
fi

# Step 8: Remove orphaned packages
log_print "${YELLOW}[8/10] Removing orphaned packages...${NC}"
apt-get autoremove -y >> "$LOGFILE" 2>&1
if [ $? -eq 0 ]; then
    log_print "${GREEN}✓ Orphaned packages removed${NC}"
else
    log_print "${YELLOW}⚠ Autoremove had warnings${NC}"
fi

# Step 8.5: Purge orphaned configuration files
log_print "${YELLOW}Purging orphaned configuration files...${NC}"
ORPHANED_CONFIGS=$(dpkg --list 2>/dev/null | grep "^rc" | cut -d " " -f 3)
if [ -n "$ORPHANED_CONFIGS" ]; then
    echo "$ORPHANED_CONFIGS" | xargs -r dpkg --purge >> "$LOGFILE" 2>&1
    log_print "${GREEN}✓ Orphaned configs purged${NC}"
else
    log_print "${GREEN}✓ No orphaned configs found${NC}"
fi

# Step 9: Clean package cache
log_print "${YELLOW}[9/10] Cleaning package cache...${NC}"
CACHE_SIZE_BEFORE=$(du -sh /var/cache/apt/archives 2>/dev/null | cut -f1)
apt-get clean >> "$LOGFILE" 2>&1
apt-get autoclean >> "$LOGFILE" 2>&1
CACHE_SIZE_AFTER=$(du -sh /var/cache/apt/archives 2>/dev/null | cut -f1)
log_print "${GREEN}✓ Package cache cleaned (was: $CACHE_SIZE_BEFORE, now: $CACHE_SIZE_AFTER)${NC}"

# Reload systemd to clean up dead service units
log_print "${YELLOW}Reloading systemd daemon...${NC}"
systemctl daemon-reload >> "$LOGFILE" 2>&1
log_print "${GREEN}✓ Systemd daemon reloaded${NC}"

# Step 10: Harden any remaining compilers (just in case)
log_print "${YELLOW}[10/10] Checking for and hardening any remaining compilers...${NC}"
COMPILERS_FOUND=0
COMPILERS="/usr/bin/gcc /usr/bin/g++ /usr/bin/cc /usr/bin/c++"
for compiler in $COMPILERS; do
    if [ -f "$compiler" ]; then
        chmod 700 "$compiler" >> "$LOGFILE" 2>&1
        log_print "${GREEN}✓ Hardened $compiler${NC}"
        COMPILERS_FOUND=1
    fi
done

if [ $COMPILERS_FOUND -eq 0 ]; then
    log_print "${GREEN}✓ No compilers found (all removed successfully)${NC}"
fi

# Final summary
log_print ""
log_print "${GREEN}================================================${NC}"
log_print "${GREEN}  Cleanup Complete!${NC}"
log_print "${GREEN}================================================${NC}"
log_print ""
log_print "Removed services:"
log_print "  ✓ ClamAV - Anti-virus (not needed)"
log_print "  ✓ Exim - Mail server (using Brevo instead)"
log_print "  ✓ Dovecot - IMAP/POP3 server (not needed)"
log_print "  ✓ SpamAssassin - Spam filtering (not needed)"
log_print "  ✓ Roundcube - Webmail interface (not needed)"
log_print "  ✓ vsftpd - FTP server masked (SFTP over SSH instead)"
log_print "  ✓ Bind - DNS server (DNS is at Cloudflare)"
log_print "  ✓ gcc/make - Build tools (not needed)"
log_print ""
log_print "Cleanup actions:"
log_print "  ✓ Orphaned packages removed"
log_print "  ✓ Package cache cleaned"
log_print "  ✓ Remaining compilers hardened (if any)"
log_print "  ✓ Backup compression set to gzip level 9"
log_print ""
log_print "Next steps:"
log_print "  1. Review cleanup log: cat $LOGFILE"
log_print "  2. Verify services removed: systemctl list-units | grep -E 'exim|dovecot|clam|spam|vsftpd'"
log_print "  3. Check disk space freed: df -h"
log_print ""

# Display before/after package count
PACKAGE_COUNT=$(dpkg --get-selections | grep -v deinstall | wc -l)
log_print "Current package count: $PACKAGE_COUNT"
log_print ""

exit 0
