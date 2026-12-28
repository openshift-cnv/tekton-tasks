# tests/lib/golden_payload.sh
# Static golden v4.21.29.rhel9-9 stage/candidate payload fixture for T-7b (VMER-2552).
# Generated directly from baseline fbc/fbc-post-release.yaml lines 138-163 with yq v4.

GOLDEN_CNV_VERSION="v4.21"
GOLDEN_SNAPSHOT_NS_NAME="cnv-fbc-tenant/cnv-fbc-v4-21-20261126-124014-000"
GOLDEN_SNAPSHOT_ID="cnv-fbc-v4-21-20261126-124014-000"
GOLDEN_RELEASE_NS_NAME="cnv-fbc-tenant/cnv-fbc-v4-21-20261126-124014-000-bcf56df-9qxtc"
GOLDEN_RELEASE_ID="cnv-fbc-v4-21-20261126-124014-000-bcf56df-9qxtc"
GOLDEN_RELEASEPLAN_ID="cnv-fbc-v4-21-index-releaseplan-stage"
GOLDEN_APPLICATION="cnv-fbc-v4-21"
GOLDEN_COMPONENT="cnv-fbc-v4-21"
GOLDEN_INDEX_IMAGE="quay.io/redhat-pending/openshift----redhat-operator-index:v4.21"
GOLDEN_FBC_FRAGMENT="quay.io/redhat-user-workloads/cnv-fbc-tenant/cnv-fbc-v4-21/cnv-fbc-v4-21@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
GOLDEN_CHANNEL="candidate"
GOLDEN_IMAGE_SHA="registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
GOLDEN_BUNDLE_VERSION="v4.21.29.rhel9-9"
GOLDEN_BUNDLE_URL="https://quay.io/redhat-user-workloads/cnv-fbc-tenant/hco-bundle-registry-v4-21:v4.21.29.rhel9-9"
FIXTURE_FBC_REPO_URL="https://github.com/openshift-cnv/cnv-fbc.git"
DEFAULT_ALLOWED_GIT_REPO_RE='^https://github\.com/openshift-cnv/cnv-fbc(\.git)?$'

golden_payload_v4_21() {
  cat <<'GOLDEN'
index_image: quay.io/redhat-pending/openshift----redhat-operator-index:v4.21
snapshot_id: cnv-fbc-v4-21-20261126-124014-000
from_index: registry-proxy.engineering.redhat.com/rh-osbs/iib-pub-pending:v4.21
fbc_fragment: quay.io/redhat-user-workloads/cnv-fbc-tenant/cnv-fbc-v4-21/cnv-fbc-v4-21@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
channel: candidate
hco_bundle_registry_by_sha: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
hco_bundle_registry_by_tag: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9:v4.21.29.rhel9-9
hco_bundle_version: v4.21.29.rhel9-9
hco_bundle_url: https://quay.io/redhat-user-workloads/cnv-fbc-tenant/hco-bundle-registry-v4-21:v4.21.29.rhel9-9
minorVersion: v4.21.29.rhel9
rhelVersion: rhel9
version: v4-21
releasePlan: stage
freightName: cnv-fbc-v4-21-20261126-124014-000
freightID: null
prNumber: null
firstRelease: false
GOLDEN
}
