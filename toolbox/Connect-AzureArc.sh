#!/usr/bin/env bash
# Onboard this Linux machine to Azure Arc with a service principal.
# Fill in the values below, then: sudo bash Connect-AzureArc.sh
# The file holds a secret - chmod 700 it and delete it afterwards.

TENANT_ID="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
SUBSCRIPTION_ID="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
RESOURCE_GROUP="rg-arc"
LOCATION="westeurope"
SP_APP_ID="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
SP_SECRET="replace-with-secret"

set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root (sudo bash $0)"
case "$TENANT_ID$SUBSCRIPTION_ID$SP_APP_ID$SP_SECRET" in
    *xxxxxxxx*|*replace-with-secret*) die "fill in the values at the top of this script first" ;;
esac

# --- distro ---------------------------------------------------------------
[ -r /etc/os-release ] || die "/etc/os-release missing - cannot tell which distro this is"
. /etc/os-release
echo "Distro: ${PRETTY_NAME:-$ID} (id=$ID, like=${ID_LIKE:-none})"

# Fedora is matched on ID only: RHEL, Rocky, Alma and Oracle carry ID_LIKE=fedora and are supported.
case "$ID" in
    fedora|arch) die "$ID is not supported by the Azure Connected Machine agent" ;;
esac

case " $ID ${ID_LIKE:-} " in
    *" debian "*|*" ubuntu "*)                          install_curl="apt-get install -y curl" ;;
    *" rhel "*|*" fedora "*|*" amzn "*|*" azurelinux "*|*" mariner "*)
                                                        install_curl="$(command -v dnf || command -v yum || command -v tdnf) install -y curl" ;;
    *" suse "*|*" sles "*|*" opensuse "*)               install_curl="zypper --non-interactive install curl" ;;
    *) die "unsupported distro '$ID' - the agent installer only drives apt, yum/dnf and zypper" ;;
esac

# --- agent ----------------------------------------------------------------
azcmagent=/opt/azcmagent/bin/azcmagent
if [ ! -x "$azcmagent" ]; then
    command -v curl >/dev/null || $install_curl
    installer=$(mktemp)
    curl -fsSL -o "$installer" https://aka.ms/azcmagent
    bash "$installer"
    rm -f "$installer"
fi

# --- connect --------------------------------------------------------------
# The secret goes through a 0600 --config file, never the command line: arguments are visible in /proc.
config=$(mktemp --suffix=.json)       # 0600; azcmagent picks the parser by extension and fails with AZCM0019 without one
trap 'rm -f "$config"' EXIT
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
cat > "$config" <<EOF
{
  "service-principal-id": "$(json_escape "$SP_APP_ID")",
  "service-principal-secret": "$(json_escape "$SP_SECRET")",
  "tenant-id": "$(json_escape "$TENANT_ID")",
  "subscription-id": "$(json_escape "$SUBSCRIPTION_ID")",
  "resource-group": "$(json_escape "$RESOURCE_GROUP")",
  "location": "$(json_escape "$LOCATION")"
}
EOF

"$azcmagent" connect --config "$config"
"$azcmagent" show
