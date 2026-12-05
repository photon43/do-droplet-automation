#!/bin/bash

# Unified HestiaCP Backup Automation v2.4
# Automated backup and cleanup with S3/Rclone and Brevo email notifications
# Automatically fixes HestiaCP config to prevent retention issues
# Installs HestiaCP package hook to auto-fix new users (BACKUPS='10')
# Run after HestiaCP installation and Rclone configuration
# Usage: ./unified-hestia-backup-automation-interactive.sh [backup|cleanup]
#
# v2.4 Changes:
# - Package hook also sets LOGIN_DISABLED='yes': new users get no HestiaCP panel login
#   (no client uses the panel). Undo per user: v-change-user-config-value <user> LOGIN_DISABLED no
#   An existing hook without that line is replaced.
# - Setup installs /usr/local/bin/mail, a minimal mail command that sends through Brevo
#   with this script's key and recipient, so chkrootkit's daily alert (which calls mail)
#   reaches someone. The mail stack is removed on these servers.
#
# v2.3 Changes:
# - Setup's printed next steps use the script's absolute path (cron cannot run ./)
#   and a one-shot crontab command instead of crontab -e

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

CONFIG_FILE="/etc/hestia/backup.conf"
BREVO_KEY_FILE="/etc/hestia/brevo.key"
BACKUP_LOG="/var/log/hestia/backup-automation.log"
CLEANUP_LOG="/var/log/hestia/cleanup-automation.log"
BACKUP_DIR="/backup"

MODE=${1:-}

# Function to log output with color
log_print() {
    echo -e "$1"
}

load_config() {
  if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
  fi
}

load_api_key() {
  if [ -f "$BREVO_KEY_FILE" ]; then
    BREVO_API_KEY=$(cat "$BREVO_KEY_FILE")
  fi
}

# Check dependencies
check_dependencies() {
  local missing=0

  # Check for bc (used for calculations)
  if ! command -v bc &> /dev/null; then
    log_print "${RED}✗ Error: 'bc' command not found. Install with: apt-get install bc${NC}"
    missing=1
  fi

  # Check for rclone
  if ! command -v rclone &> /dev/null; then
    log_print "${RED}✗ Error: 'rclone' command not found. Is Rclone installed?${NC}"
    missing=1
  fi

  # Check for HestiaCP commands
  if [ ! -f "/usr/local/hestia/bin/v-list-users" ]; then
    log_print "${RED}✗ Error: HestiaCP not found. Is HestiaCP installed?${NC}"
    missing=1
  fi

  if [ $missing -eq 1 ]; then
    exit 1
  fi
}

# Fix HestiaCP configuration to prevent retention issues
fix_hestia_config() {
  log_print ""
  log_print "${YELLOW}Checking HestiaCP configuration...${NC}"

  local changes_made=0

  # Fix 1: Remove rclone from BACKUP_SYSTEM so only our script manages S3
  local current_backup_system=$(grep "^BACKUP_SYSTEM=" /usr/local/hestia/conf/hestia.conf | cut -d"'" -f2)

  if [[ "$current_backup_system" == *"rclone"* ]]; then
    log_print "${YELLOW}→ Fixing BACKUP_SYSTEM (removing rclone - our script will manage S3)${NC}"
    sed -i "s/BACKUP_SYSTEM='rclone,local'/BACKUP_SYSTEM='local'/" /usr/local/hestia/conf/hestia.conf
    sed -i "s/BACKUP_SYSTEM='local,rclone'/BACKUP_SYSTEM='local'/" /usr/local/hestia/conf/hestia.conf
    changes_made=1
  fi

  # Fix 2: Set user backup quota to 10 (not 1) to allow multiple backups
  local users=$(/usr/local/hestia/bin/v-list-users plain | grep -v "^root" | awk '{print $1}')

  for user in $users; do
    local user_conf="/usr/local/hestia/data/users/$user/user.conf"

    if [ -f "$user_conf" ]; then
      local current_backups=$(grep "^BACKUPS=" "$user_conf" | cut -d"'" -f2)

      if [ "$current_backups" = "1" ]; then
        log_print "${YELLOW}→ Fixing backup quota for user: $user (1 → 10 backups)${NC}"
        sed -i "s/BACKUPS='1'/BACKUPS='10'/" "$user_conf"
        sed -i "s/U_BACKUPS='1'/U_BACKUPS='10'/" "$user_conf"
        changes_made=1
      fi
    fi
  done

  if [ $changes_made -eq 1 ]; then
    log_print "${GREEN}✓ HestiaCP configuration fixed${NC}"
  else
    log_print "${GREEN}✓ HestiaCP configuration already correct${NC}"
  fi
  log_print ""
}

# Install HestiaCP package hook to auto-fix new users
install_hestiacp_hook() {
  log_print ""
  log_print "${YELLOW}Installing HestiaCP package hook for new users...${NC}"

  local hook_file="/usr/local/hestia/data/packages/default.sh"

  if [ -f "$hook_file" ] && grep -q "LOGIN_DISABLED" "$hook_file"; then
    log_print "${GREEN}✓ HestiaCP hook already installed${NC}"
    log_print ""
    return 0
  fi

  cat > "$hook_file" << 'HOOK_EOF'
#!/bin/bash
#
# HestiaCP Default Package Hook
# Runs from v-add-user after user.conf is written:
#   BACKUPS='10' (not 1) and LOGIN_DISABLED='yes' (no panel login) for new users
#

USERNAME=$1
USER_CONF="/usr/local/hestia/data/users/$USERNAME/user.conf"
LOG_FILE="/var/log/hestia/package-hooks.log"

mkdir -p /var/log/hestia

if [ -f "$USER_CONF" ]; then
    sed -i "s/BACKUPS='1'/BACKUPS='10'/" "$USER_CONF"
    sed -i "s/^LOGIN_DISABLED='no'/LOGIN_DISABLED='yes'/" "$USER_CONF"
    echo "$(date +%Y-%m-%d_%H:%M:%S) - BACKUPS='10', LOGIN_DISABLED='yes' for: $USERNAME" >> "$LOG_FILE"
fi

exit 0
HOOK_EOF

  chmod +x "$hook_file"

  if [ -f "$hook_file" ] && [ -x "$hook_file" ]; then
    log_print "${GREEN}✓ HestiaCP hook installed successfully${NC}"
    log_print "${GREEN}  → New users will automatically get BACKUPS='10' and no panel login${NC}"
  else
    log_print "${RED}✗ Failed to install HestiaCP hook${NC}"
  fi

  log_print ""
}

# Install /usr/local/bin/mail: sends through Brevo (chkrootkit's daily alert calls mail)
install_mail_shim() {
  log_print ""
  log_print "${YELLOW}Installing mail command (alerts through Brevo)...${NC}"
  if [ -e /usr/local/bin/mail ] && ! grep -q 'sends through Brevo' /usr/local/bin/mail; then
    log_print "${RED}✗ /usr/local/bin/mail exists and is not ours; left alone${NC}"
    return 1
  fi
  cat > /usr/local/bin/mail << 'SHIM_EOF'
#!/bin/bash
# /usr/local/bin/mail: minimal `mail -s SUBJECT RECIPIENT < body` that sends through Brevo's API,
# using the backup script's key (/etc/hestia/brevo.key) and recipient (/etc/hestia/backup.conf).
# The recipient argument is ignored: everything goes to TO_EMAIL. Exits non-zero if Brevo refuses.
source /etc/hestia/backup.conf 2>/dev/null; K=$(cat /etc/hestia/brevo.key 2>/dev/null)
[ -n "$K" ] && [ -n "$TO_EMAIL" ] && [ -n "$FROM_EMAIL" ] || { echo "mail: Brevo key or backup.conf missing" >&2; exit 1; }
[ "$1" = "--check" ] && { echo "mail: ready (to $TO_EMAIL)"; exit 0; }
[ -e /run/mail-shim.hold ] && { cat > /dev/null; exit 0; }
S="(no subject)"; while getopts "s:" o; do [ $o = s ] && S=$OPTARG; done
B=$(cat | head -c 90000)
J=$(python3 -c 'import json,sys;print(json.dumps({"sender":{"name":"Server alert "+sys.argv[1],"email":sys.argv[2]},"to":[{"email":sys.argv[3]}],"subject":sys.argv[4],"textContent":sys.argv[5] or "(empty)"}))' "$(hostname)" "$FROM_EMAIL" "$TO_EMAIL" "$S" "$B")
c=$(curl -s -o /tmp/mail-brevo.out -w '%{http_code}' -X POST https://api.brevo.com/v3/smtp/email -H "api-key: $K" -H 'Content-Type: application/json' -H 'accept: application/json' -d "$J")
[ "$c" = 201 ] || { echo "mail: Brevo returned $c: $(cat /tmp/mail-brevo.out)" >&2; exit 1; }
SHIM_EOF
  chmod 755 /usr/local/bin/mail
  if /usr/local/bin/mail --check > /dev/null 2>&1; then
    log_print "${GREEN}✓ /usr/local/bin/mail installed (sends to $TO_EMAIL through Brevo)${NC}"
  else
    log_print "${RED}✗ /usr/local/bin/mail installed but cannot find the key or config${NC}"
  fi
  log_print ""
}

setup_interactive() {
  mkdir -p "$(dirname "$CONFIG_FILE")"
  mkdir -p "/var/log/hestia"

  log_print "${GREEN}================================================${NC}"
  log_print "${GREEN}  HestiaCP Backup Automation Setup v2.4${NC}"
  log_print "${GREEN}================================================${NC}"
  log_print ""

  read -p "Enter S3 Bucket Name (e.g., gestalt.digital-ocean): " RCLONE_BUCKET
  read -p "Enter Rclone Remote Name (e.g., s3-gestalt): " RCLONE_REMOTE
  read -p "Enter Email Recipient (e.g., admin@example.com): " TO_EMAIL
  read -p "Enter Retention Days for Cleanup (e.g., 42 for 6 weeks): " RETENTION_DAYS
  read -p "Enter Schedule Label (optional, e.g., production): " SCHEDULE_LABEL
  read -sp "Enter Brevo API Key: " BREVO_API_KEY
  echo ""

  # Fix HestiaCP configuration before saving our config
  fix_hestia_config

  # Install package hook for new users
  install_hestiacp_hook

  FROM_EMAIL="noreply@serveradmin.11massmedia.com"

  tee "$CONFIG_FILE" > /dev/null <<EOF
RCLONE_BUCKET="$RCLONE_BUCKET"
RCLONE_REMOTE="$RCLONE_REMOTE"
TO_EMAIL="$TO_EMAIL"
FROM_EMAIL="$FROM_EMAIL"
RETENTION_DAYS="$RETENTION_DAYS"
SCHEDULE_LABEL="$SCHEDULE_LABEL"
EOF

  echo "$BREVO_API_KEY" > "$BREVO_KEY_FILE"
  chmod 600 "$CONFIG_FILE"
  chmod 600 "$BREVO_KEY_FILE"

  log_print ""
  log_print "${GREEN}✓ Configuration saved securely${NC}"

  install_mail_shim
  log_print ""
  log_print "Setup complete! Next steps:"
  log_print "  1. Disable HestiaCP's built-in backup cron:"
  log_print "     sed -i 's|10 05 \* \* \* sudo /usr/local/hestia/bin/v-backup-users|#10 05 \* \* \* sudo /usr/local/hestia/bin/v-backup-users|' /var/spool/cron/crontabs/hestiaweb"
  log_print ""
  SELF=$(readlink -f "$0")
  log_print "  2. Test backup: $SELF backup"
  log_print "  3. Test cleanup: $SELF cleanup"
  log_print ""
  log_print "  4. Install the cron jobs (Saturday 7 AM / 10 AM UTC), no editor needed:"
  log_print "     S=$SELF"
  log_print "     L=/var/log/hestia"
  log_print '     (crontab -l 2>/dev/null; echo "0 7 * * 6 $S backup >> $L/backup-automation.log 2>&1"; echo "0 10 * * 6 $S cleanup >> $L/cleanup-automation.log 2>&1") | crontab -'
  log_print "     crontab -l"
  log_print ""
}

log_backup() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" >> "$BACKUP_LOG"
  echo "$1"
}

log_cleanup() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" >> "$CLEANUP_LOG"
  echo "$1"
}

get_real_users() {
  /usr/local/hestia/bin/v-list-users plain | grep -v "^root" | awk '{print $1}'
}

backup_user() {
  local user=$1
  local start_backup=$(date +%s)

  log_backup "Starting backup for user: $user"

  /usr/local/hestia/bin/v-backup-user "$user" > /dev/null 2>&1

  if [ $? -eq 0 ]; then
    RECENT_BACKUP=$(ls -t "$BACKUP_DIR"/${user}.*.tar 2>/dev/null | head -1)

    if [ -f "$RECENT_BACKUP" ]; then
      BACKUP_SIZE=$(du -h "$RECENT_BACKUP" | cut -f1)
      BACKUP_SIZE_BYTES=$(du -b "$RECENT_BACKUP" | cut -f1)
      TOTAL_SIZE=$((TOTAL_SIZE + BACKUP_SIZE_BYTES))

      rclone copy "$RECENT_BACKUP" "$RCLONE_REMOTE:$RCLONE_BUCKET/" --progress > /dev/null 2>&1

      if [ $? -eq 0 ]; then
        log_backup "✓ Backup successful: $user (Size: $BACKUP_SIZE)"
        rm "$RECENT_BACKUP"
        log_backup "✓ Local backup deleted: $user"
        SUCCESSFUL_BACKUPS=$((SUCCESSFUL_BACKUPS + 1))

        END_BACKUP=$(date +%s)
        BACKUP_DURATION=$((END_BACKUP - start_backup))

        BACKUP_DETAILS="$BACKUP_DETAILS<tr><td><strong>$user</strong></td><td>✓ Success</td><td>$BACKUP_SIZE</td><td>${BACKUP_DURATION}s</td></tr>"
      else
        log_backup "✗ S3 upload failed: $user"
        FAILED_BACKUPS=$((FAILED_BACKUPS + 1))
        BACKUP_DETAILS="$BACKUP_DETAILS<tr><td><strong>$user</strong></td><td>✗ S3 Upload Failed</td><td>-</td><td>-</td></tr>"
      fi
    else
      log_backup "✗ Backup file not found: $user"
      FAILED_BACKUPS=$((FAILED_BACKUPS + 1))
      BACKUP_DETAILS="$BACKUP_DETAILS<tr><td><strong>$user</strong></td><td>✗ Backup File Not Found</td><td>-</td><td>-</td></tr>"
    fi
  else
    log_backup "✗ Backup command failed: $user"
    FAILED_BACKUPS=$((FAILED_BACKUPS + 1))
    BACKUP_DETAILS="$BACKUP_DETAILS<tr><td><strong>$user</strong></td><td>✗ Backup Failed</td><td>-</td><td>-</td></tr>"
  fi
}

send_backup_email() {
  local end_time=$(date +%s)
  local total_duration=$((end_time - BACKUP_START_TIME))
  local total_size_gb=$(echo "scale=2; $TOTAL_SIZE / 1024 / 1024 / 1024" | bc)

  local payload=$(cat <<'PAYLOAD'
{
  "sender": {
    "name": "Backup Automation v2.4",
    "email": "X_FROM_EMAIL"
  },
  "to": [{
    "email": "X_TO_EMAIL"
  }],
  "subject": "Backup Report - X_HOSTNAME - X_SUCCESSFUL/X_TOTAL Successful",
  "htmlContent": "<html><body><h2>Automated Backup Report - X_HOSTNAME</h2><h3>Summary</h3><p><strong>Total Users Backed Up:</strong> X_SUCCESSFUL / X_TOTAL<br><strong>Failed Backups:</strong> X_FAILED<br><strong>Total Data Transferred:</strong> X_SIZE_GB GB<br><strong>Duration:</strong> X_DURATION s<br><strong>Date:</strong> X_DATE</p><h3>Detailed Results</h3><table border=\"1\" cellpadding=\"10\"><tr><th>User</th><th>Status</th><th>Size</th><th>Duration</th></tr>X_DETAILS</table></body></html>"
}
PAYLOAD
)

  payload="${payload//X_FROM_EMAIL/$FROM_EMAIL}"
  payload="${payload//X_TO_EMAIL/$TO_EMAIL}"
  payload="${payload//X_HOSTNAME/$(hostname)}"
  payload="${payload//X_SUCCESSFUL/$SUCCESSFUL_BACKUPS}"
  payload="${payload//X_TOTAL/$TOTAL_USERS}"
  payload="${payload//X_FAILED/$FAILED_BACKUPS}"
  payload="${payload//X_SIZE_GB/$total_size_gb}"
  payload="${payload//X_DURATION/$total_duration}"
  payload="${payload//X_DATE/$(date '+%Y-%m-%d %H:%M:%S UTC')}"
  payload="${payload//X_DETAILS/$BACKUP_DETAILS}"

  curl -X POST https://api.brevo.com/v3/smtp/email \
    -H "accept: application/json" \
    -H "api-key: $BREVO_API_KEY" \
    -H "Content-Type: application/json" \
    -d "$payload" > /dev/null 2>&1

  log_backup "Email report sent to: $TO_EMAIL"
}

cleanup_user_backups() {
  local user=$1

  log_cleanup "Scanning backups for user: $user"

  # Use process substitution instead of pipe to preserve variables
  while read -r size filename; do
    local file_date=$(echo "$filename" | grep -oP '\d{4}-\d{2}-\d{2}' | head -1)

    if [ -z "$file_date" ]; then
      continue
    fi

    local file_epoch=$(date -d "$file_date" +%s 2>/dev/null || echo "0")
    if [ "$file_epoch" = "0" ]; then
      continue
    fi

    local current_epoch=$(date +%s)
    local age_seconds=$((current_epoch - file_epoch))
    local age_days=$((age_seconds / 86400))

    if [ $age_days -gt $RETENTION_DAYS ]; then
      local size_mb=$((size / 1024 / 1024))
      log_cleanup "  → Deleting: $filename (age: ${age_days}d, size: ${size_mb}MB)"

      if rclone delete "$RCLONE_REMOTE:$RCLONE_BUCKET/$filename" 2>/dev/null; then
        TOTAL_DELETED=$((TOTAL_DELETED + 1))
        TOTAL_SIZE_FREED=$((TOTAL_SIZE_FREED + size))

        local user_size_mb=$((size / 1024 / 1024))
        CLEANUP_DETAILS="$CLEANUP_DETAILS<tr><td><strong>$user</strong></td><td>Deleted 1 file</td><td>${user_size_mb}MB</td></tr>"
      else
        log_cleanup "  ✗ Failed to delete: $filename"
      fi
    fi
  done < <(rclone ls "$RCLONE_REMOTE:$RCLONE_BUCKET/" 2>/dev/null | grep " ${user}\.")
}

send_cleanup_email() {
  local end_time=$(date +%s)
  local total_duration=$((end_time - CLEANUP_START_TIME))
  local total_size_gb=$(echo "scale=2; $TOTAL_SIZE_FREED / 1024 / 1024 / 1024" | bc)

  local payload=$(cat <<'PAYLOAD'
{
  "sender": {
    "name": "Backup Cleanup v2.4",
    "email": "X_FROM_EMAIL"
  },
  "to": [{
    "email": "X_TO_EMAIL"
  }],
  "subject": "Cleanup Report - X_HOSTNAME - X_DELETED Files Removed",
  "htmlContent": "<html><body><h2>Automated Backup Cleanup Report - X_HOSTNAME</h2><h3>Summary</h3><p><strong>Total Files Deleted:</strong> X_DELETED<br><strong>Total Space Freed:</strong> X_SIZE_GB GB<br><strong>Retention Policy:</strong> X_RETENTION days<br><strong>Duration:</strong> X_DURATION s<br><strong>Date:</strong> X_DATE</p><h3>Detailed Results</h3><table border=\"1\" cellpadding=\"10\"><tr><th>User</th><th>Action</th><th>Space Freed</th></tr>X_DETAILS</table></body></html>"
}
PAYLOAD
)

  payload="${payload//X_FROM_EMAIL/$FROM_EMAIL}"
  payload="${payload//X_TO_EMAIL/$TO_EMAIL}"
  payload="${payload//X_HOSTNAME/$(hostname)}"
  payload="${payload//X_DELETED/$TOTAL_DELETED}"
  payload="${payload//X_SIZE_GB/$total_size_gb}"
  payload="${payload//X_RETENTION/$RETENTION_DAYS}"
  payload="${payload//X_DURATION/$total_duration}"
  payload="${payload//X_DATE/$(date '+%Y-%m-%d %H:%M:%S UTC')}"
  payload="${payload//X_DETAILS/$CLEANUP_DETAILS}"

  curl -X POST https://api.brevo.com/v3/smtp/email \
    -H "accept: application/json" \
    -H "api-key: $BREVO_API_KEY" \
    -H "Content-Type: application/json" \
    -d "$payload" > /dev/null 2>&1

  log_cleanup "Email report sent to: $TO_EMAIL"
}

run_backup() {
  log_backup "=========================================="
  log_backup "Starting automated backup cycle (v2.4)"
  log_backup "=========================================="

  TOTAL_USERS=0
  SUCCESSFUL_BACKUPS=0
  FAILED_BACKUPS=0
  TOTAL_SIZE=0
  BACKUP_START_TIME=$(date +%s)
  BACKUP_DETAILS=""

  while read user; do
    TOTAL_USERS=$((TOTAL_USERS + 1))
    backup_user "$user"
  done < <(get_real_users)

  if [ $TOTAL_USERS -eq 0 ]; then
    log_backup "No users with domains found. Skipping backup cycle."
  else
    send_backup_email
  fi

  log_backup "=========================================="
  log_backup "Backup cycle complete"
  log_backup "Success: $SUCCESSFUL_BACKUPS | Failed: $FAILED_BACKUPS"
  log_backup "=========================================="
}

run_cleanup() {
  log_cleanup "=========================================="
  log_cleanup "Starting backup cleanup cycle (v2.4)"
  log_cleanup "=========================================="

  TOTAL_DELETED=0
  TOTAL_SIZE_FREED=0
  CLEANUP_START_TIME=$(date +%s)
  CLEANUP_DETAILS=""

  while read user; do
    cleanup_user_backups "$user"
  done < <(get_real_users)

  send_cleanup_email

  log_cleanup "=========================================="
  log_cleanup "Cleanup cycle complete"
  log_cleanup "Total Deleted: $TOTAL_DELETED | Space Freed: $(echo "scale=2; $TOTAL_SIZE_FREED / 1024 / 1024 / 1024" | bc)GB"
  log_cleanup "=========================================="
}

# Main execution
if [ -z "$MODE" ]; then
  if [ ! -f "$CONFIG_FILE" ]; then
    setup_interactive
    exit 0
  else
    echo "Usage: $0 [backup|cleanup]"
    echo ""
    echo "Configuration exists. Run:"
    echo "  $0 backup  - Run backup cycle"
    echo "  $0 cleanup - Run cleanup cycle"
    exit 1
  fi
fi

# Check dependencies before running
check_dependencies

load_config
load_api_key

case "$MODE" in
  backup)
    run_backup
    ;;
  cleanup)
    run_cleanup
    ;;
  *)
    echo "Usage: $0 [backup|cleanup]"
    exit 1
    ;;
esac
