#!/usr/bin/env bash
# One attempt to create an Always Free Oracle Cloud Ampere A1 server
# (VM.Standard.A1.Flex, 2 OCPU / 12 GB, Ubuntu 24.04 aarch64).
# Run by .github/workflows/oci-a1-retry.yml on a schedule.
#
# Writes "result=<value>" to $GITHUB_OUTPUT (when set):
#   created   - the server was created on this run
#   exists    - an A1 server already exists, nothing to do
#   retry     - Oracle had no capacity / asked us to slow down; try next run
# Exits non-zero only for real problems (bad secrets, limits, unknown errors).
#
# When a server exists, it writes its details (including the public IP) to the file
# named by $DETAILS_FILE, for the workflow to email. That file is never printed.
#
# It never prints OCIDs, keys or the public IP, so the logs are safe in a public repo.

set -euo pipefail

OCPUS=2
MEMORY_GB=12
FREE_OCPU=2           # this tenancy's A1 limit
FREE_MEM_GB=12
FREE_STORAGE_GB=200   # Always Free boot + block volume storage
BOOT_VOLUME_GB=47     # Oracle's default boot volume size for this image
SHAPE="VM.Standard.A1.Flex"
INSTANCE_NAME="a1-free-ubuntu"
VCN_NAME="a1-vcn"
VCN_CIDR="10.1.0.0/16"
SUBNET_NAME="a1-public-subnet"
SUBNET_CIDR="10.1.0.0/24"
IGW_NAME="a1-igw"

: "${OCI_TENANCY_OCID:?missing}"
: "${SSH_PUBLIC_KEY:?missing}"
COMPARTMENT="$OCI_TENANCY_OCID"   # root compartment

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

log() { echo "[$(date -u +%H:%M:%S)] $*"; }

# Writes the server's details to $DETAILS_FILE (if set) without printing them.
# Waits up to about 6 minutes for the server to be RUNNING with a public IP.
write_details() {
  local id="$1" state="" ip="" priv="" inst="" vnics="" i
  [[ -n "${DETAILS_FILE:-}" ]] || return 0
  for i in $(seq 1 36); do
    inst="$(oci_json compute instance get --instance-id "$id" || true)"; [[ -n "$inst" ]] || inst='{}'
    state="$(jq -r '.data["lifecycle-state"] // empty' <<<"$inst" 2>/dev/null || true)"
    vnics="$(oci_json compute instance list-vnics --compartment-id "$COMPARTMENT" --instance-id "$id" || true)"; [[ -n "$vnics" ]] || vnics='{}'
    ip="$(jq -r '[(.data // [])[] | .["public-ip"] // empty][0] // empty' <<<"$vnics" 2>/dev/null || true)"
    priv="$(jq -r '[(.data // [])[] | .["private-ip"] // empty][0] // empty' <<<"$vnics" 2>/dev/null || true)"
    if [[ "$state" == "RUNNING" && -n "$ip" ]]; then break; fi
    sleep 10
  done
  if [[ -n "$ip" ]]; then echo "::add-mask::$ip"; fi
  log "Server state: ${state:-unknown}. Public IP found: $([[ -n "$ip" ]] && echo yes || echo not yet)."
  {
    echo "Your free Oracle Cloud A1 server is ready."
    echo
    echo "Name:          $(jq -r '.data["display-name"] // "a1-free-ubuntu"' <<<"$inst" 2>/dev/null)"
    echo "State:         ${state:-unknown}"
    echo "Shape:         $SHAPE, $OCPUS OCPU / $MEMORY_GB GB memory (Always Free)"
    echo "Image:         Canonical Ubuntu 24.04 (Arm, aarch64)"
    echo "Region:        $(jq -r '.data.region // "ap-mumbai-1"' <<<"$inst" 2>/dev/null)"
    echo "Availability:  $AD"
    echo "Public IP:     ${ip:-not assigned yet, see the Oracle console}"
    echo "Private IP:    ${priv:-unknown}"
    echo "Open ports:    22 (SSH) only"
    echo "Created:       $(jq -r '.data["time-created"] // "unknown"' <<<"$inst" 2>/dev/null)"
    echo
    echo "Connect from Windows PowerShell:"
    echo "  ssh -i \$HOME\\.ssh\\id_rsa ubuntu@${ip:-<public-ip>}"
    echo
    echo "Oracle console: Compute > Instances > a1-free-ubuntu"
    echo "The retry workflow turns itself off after this email."
  } > "$DETAILS_FILE"
}
set_result() {
  log "Result: $1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then echo "result=$1" >> "$GITHUB_OUTPUT"; fi
}

# oci wrapper: JSON on stdout, errors kept in $WORK/err
oci_json() { oci "$@" 2> "$WORK/err"; }

fail() {
  log "ERROR: $*"
  if [[ -s "$WORK/err" ]]; then
    # Show Oracle's error code and message only.
    jq -r '"  code: \(.code // "?")  status: \(.status // "?")\n  message: \(.message // "?")"' \
      < <(sed -n '/{/,$p' "$WORK/err") 2>/dev/null || sed -n '1,5p' "$WORK/err"
  fi
  exit 1
}

if [[ "$OCPUS" -gt "$FREE_OCPU" || "$MEMORY_GB" -gt "$FREE_MEM_GB" ]]; then
  fail "refusing: $OCPUS OCPU / $MEMORY_GB GB is above the free limit"
fi
case "$SSH_PUBLIC_KEY" in
  ssh-rsa\ *|ssh-ed25519\ *|ecdsa-sha2-*) ;;
  *) fail "SSH_PUBLIC_KEY does not look like a public key (it should start with ssh-rsa or ssh-ed25519)" ;;
esac
printf '%s\n' "$SSH_PUBLIC_KEY" > "$WORK/ssh.pub"

# ---- Account check ---------------------------------------------------------------
log "Checking the API key works..."
AD="$(oci_json iam availability-domain list --compartment-id "$COMPARTMENT" | jq -r '.data[0].name // empty')" \
  || fail "could not reach Oracle with these secrets (check user, tenancy, fingerprint, key and region)"
[[ -n "$AD" ]] || fail "no availability domain found; check OCI_REGION is ap-mumbai-1"
log "Availability domain found."

# ---- Already have an A1 server? ---------------------------------------------------
oci_json compute instance list --compartment-id "$COMPARTMENT" --all > "$WORK/instances.json" \
  || fail "could not list instances"
[[ -s "$WORK/instances.json" ]] || echo '{"data":[]}' > "$WORK/instances.json"

LIVE_A1="$(jq --arg s "$SHAPE" '[.data[] | select(.shape==$s and (.["lifecycle-state"] | IN("TERMINATED","TERMINATING") | not))]' "$WORK/instances.json")"
if [[ "$(jq 'length' <<<"$LIVE_A1")" -gt 0 ]]; then
  log "An A1 server already exists ($(jq -r '.[0]["display-name"] + " is " + .[0]["lifecycle-state"]' <<<"$LIVE_A1")). Nothing to do."
  write_details "$(jq -r '.[0].id' <<<"$LIVE_A1")"
  set_result exists
  exit 0
fi

# ---- Always Free guards ------------------------------------------------------
USED_OCPU="$(jq '[.[] | .["shape-config"].ocpus // 0] | add // 0' <<<"$LIVE_A1")"
USED_MEM="$(jq '[.[] | .["shape-config"]["memory-in-gbs"] // 0] | add // 0' <<<"$LIVE_A1")"
if awk -v u="$USED_OCPU" -v m="$USED_MEM" -v o="$OCPUS" -v g="$MEMORY_GB" -v fo="$FREE_OCPU" -v fm="$FREE_MEM_GB" \
     'BEGIN{exit !((u+o)>fo || (m+g)>fm)}'; then
  fail "refusing: A1 in use $USED_OCPU OCPU / $USED_MEM GB plus this server would pass the free limit"
fi

BOOT="$(oci_json bv boot-volume list --compartment-id "$COMPARTMENT" --availability-domain "$AD" --all)" || fail "could not list boot volumes"
BLOCK="$(oci_json bv volume list --compartment-id "$COMPARTMENT" --all)" || fail "could not list block volumes"
[[ -n "$BOOT" ]] || BOOT='{"data":[]}'
[[ -n "$BLOCK" ]] || BLOCK='{"data":[]}'
USED_STORAGE="$(printf '%s\n%s\n' "$BOOT" "$BLOCK" | jq -s '[.[] | (.data // [])[] | select(.["lifecycle-state"] | IN("TERMINATED","TERMINATING") | not) | .["size-in-gbs"]] | add // 0')"
if awk -v u="$USED_STORAGE" -v b="$BOOT_VOLUME_GB" -v f="$FREE_STORAGE_GB" 'BEGIN{exit !((u+b)>f)}'; then
  fail "refusing: $USED_STORAGE GB of storage in use; a $BOOT_VOLUME_GB GB boot disk would pass the free $FREE_STORAGE_GB GB"
fi
log "Free-tier check OK: A1 in use $USED_OCPU OCPU / $USED_MEM GB, storage in use $USED_STORAGE GB."

# ---- Network (created once, reused after) ------------------------------------------------
VCN="$(oci_json network vcn list --compartment-id "$COMPARTMENT" --all \
  | jq -c --arg n "$VCN_NAME" '[(.data // [])[] | select(.["display-name"]==$n and .["lifecycle-state"]=="AVAILABLE")][0] // empty')"
if [[ -z "$VCN" ]]; then
  log "Creating network $VCN_NAME..."
  VCN="$(oci_json network vcn create --compartment-id "$COMPARTMENT" --display-name "$VCN_NAME" \
    --cidr-blocks "[\"$VCN_CIDR\"]" --dns-label a1vcn --wait-for-state AVAILABLE | jq -c '.data')" \
    || fail "could not create the VCN"
fi
VCN_ID="$(jq -r '.id' <<<"$VCN")"
RT_ID="$(jq -r '.["default-route-table-id"]' <<<"$VCN")"
SECLIST_ID="$(jq -r '.["default-security-list-id"]' <<<"$VCN")"

IGW_ID="$(oci_json network internet-gateway list --compartment-id "$COMPARTMENT" --vcn-id "$VCN_ID" | jq -r '(.data // [])[0].id // empty')"
if [[ -z "$IGW_ID" ]]; then
  log "Creating internet gateway..."
  IGW_ID="$(oci_json network internet-gateway create --compartment-id "$COMPARTMENT" --vcn-id "$VCN_ID" \
    --is-enabled true --display-name "$IGW_NAME" --wait-for-state AVAILABLE | jq -r '.data.id')" \
    || fail "could not create the internet gateway"
fi

HAS_ROUTE="$(oci_json network route-table get --rt-id "$RT_ID" | jq '[.data["route-rules"][] | select(.destination=="0.0.0.0/0")] | length')"
if [[ "$HAS_ROUTE" -eq 0 ]]; then
  log "Adding internet route..."
  oci_json network route-table update --rt-id "$RT_ID" --force \
    --route-rules "[{\"destination\":\"0.0.0.0/0\",\"destinationType\":\"CIDR_BLOCK\",\"networkEntityId\":\"$IGW_ID\"}]" > /dev/null \
    || fail "could not add the internet route"
fi

SUBNET_ID="$(oci_json network subnet list --compartment-id "$COMPARTMENT" --vcn-id "$VCN_ID" --all \
  | jq -r --arg n "$SUBNET_NAME" '[(.data // [])[] | select(.["display-name"]==$n and .["lifecycle-state"]=="AVAILABLE")][0].id // empty')"
if [[ -z "$SUBNET_ID" ]]; then
  # The VCN's default security list only allows SSH (22) and ICMP in.
  log "Creating public subnet $SUBNET_NAME (SSH only)..."
  SUBNET_ID="$(oci_json network subnet create --compartment-id "$COMPARTMENT" --vcn-id "$VCN_ID" \
    --display-name "$SUBNET_NAME" --cidr-block "$SUBNET_CIDR" --dns-label a1pub \
    --route-table-id "$RT_ID" --security-list-ids "[\"$SECLIST_ID\"]" \
    --prohibit-public-ip-on-vnic false --wait-for-state AVAILABLE | jq -r '.data.id')" \
    || fail "could not create the subnet"
fi

# ---- Image: newest Canonical Ubuntu 24.04 aarch64 (not Minimal) ----------------------------
IMAGE_ID="$(oci_json compute image list --compartment-id "$COMPARTMENT" \
  --operating-system "Canonical Ubuntu" --operating-system-version "24.04" --shape "$SHAPE" \
  --sort-by TIMECREATED --sort-order DESC --all \
  | jq -r '[(.data // [])[] | select((.["display-name"] | test("aarch64")) and (.["display-name"] | test("Minimal") | not))][0].id // empty')"
[[ -n "$IMAGE_ID" ]] || fail "no Ubuntu 24.04 aarch64 image found"

# ---- One launch attempt ------------------------------------------------------------
log "Trying to create $INSTANCE_NAME ($OCPUS OCPU / $MEMORY_GB GB)..."
set +e
oci compute instance launch --compartment-id "$COMPARTMENT" --availability-domain "$AD" \
  --display-name "$INSTANCE_NAME" --shape "$SHAPE" \
  --shape-config "{\"ocpus\":$OCPUS,\"memoryInGBs\":$MEMORY_GB}" \
  --image-id "$IMAGE_ID" --subnet-id "$SUBNET_ID" --assign-public-ip true \
  --ssh-authorized-keys-file "$WORK/ssh.pub" > "$WORK/launch.json" 2> "$WORK/err"
CODE=$?
set -e

if [[ $CODE -eq 0 ]]; then
  log "SUCCESS: Oracle accepted the server. Waiting for it to boot..."
  write_details "$(jq -r '.data.id' "$WORK/launch.json")"
  set_result created
  exit 0
fi

ERR="$(cat "$WORK/err")"
if grep -qiE 'out of (host )?capacity' <<<"$ERR"; then
  log "Oracle is out of A1 capacity right now. The next scheduled run will try again."
  set_result retry
  exit 0
elif grep -qiE 'TooManyRequests|"status": *429' <<<"$ERR"; then
  log "Oracle asked to slow down (too many requests). The next scheduled run will try again."
  set_result retry
  exit 0
elif grep -qiE '"status": *5[0-9][0-9]|timed out|Connection' <<<"$ERR"; then
  log "Temporary Oracle or network error. The next scheduled run will try again."
  set_result retry
  exit 0
else
  fail "Oracle refused the launch for another reason"
fi
