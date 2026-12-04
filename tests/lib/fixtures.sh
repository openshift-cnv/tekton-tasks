# tests/lib/fixtures.sh
# Layer 3 JSON & Git fixtures for Snapshot, Release, Smartsheet, and Tekton TaskRunList.

COL_ID_NAME=1001
COL_ID_BUNDLEID=1002
COL_ID_FBC_STAGE=1003
COL_ID_FBC_STAGE_RUN=1004
COL_ID_FBC_STAGE_CHANNEL=1005
COL_ID_FBC_PROD=1006
COL_ID_FBC_PROD_RUN=1007
COL_ID_FBC_PROD_CHANNEL=1008
COL_ID_CANDIDATE_PROD=1009
COL_ID_CANDIDATE_DATE=1010
COL_ID_STABLE_PROD=1011
COL_ID_STABLE_DATE=1012

seed_fbc_commit() {
  local cnv_ver="$1" channel="$2" image="$3" bundle_ver="$4" bundle_url="$5" omit_file="${6:-false}"
  local work="${SANDBOX}/seed-fbc-work"
  rm -rf "${work}"
  "${REAL_GIT}" clone -q "file://${BARE_FBC_REPO}" "${work}" 2>/dev/null
  mkdir -p "${work}/${cnv_ver}"
  if [[ "${omit_file}" == "true" ]]; then
    rm -f "${work}/${cnv_ver}/updated_image.yaml"
    echo "catalog-only change" > "${work}/${cnv_ver}/rebuild.changelog"
  else
    local image_yaml="${image}"
    if [[ "${image}" == @* ]]; then
      image_yaml="\"${image}\""
    fi
    cat > "${work}/${cnv_ver}/updated_image.yaml" <<EOF
channel: ${channel}
hco-bundle-url: ${bundle_url}
hco-bundle-version: ${bundle_ver}
image: ${image_yaml}
EOF
  fi
  "${REAL_GIT}" -C "${work}" add -A
  GIT_AUTHOR_DATE="2026-11-26T12:00:00Z" GIT_COMMITTER_DATE="2026-11-26T12:00:00Z" \
    "${REAL_GIT}" -C "${work}" -c user.name="test" -c user.email="test@redhat.com" \
    commit -q --allow-empty -m "Update hco-bundle-registry:${bundle_ver} on ${channel} channel"
  "${REAL_GIT}" -C "${work}" push -q origin main
  "${REAL_GIT}" -C "${work}" rev-parse HEAD
  rm -rf "${work}"
}

seed_payload_lane_commit() {
  local lane_rel="$1" remote_ver="$2" channel="${3:-candidate}" ver_slug="${4:-v4-21}"
  local work="${SANDBOX}/seed-payload-work"
  rm -rf "${work}"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" clone -q "file://${BARE_PAYLOAD_REPO}" "${work}" 2>/dev/null
  mkdir -p "$(dirname "${work}/${lane_rel}")"
  cat > "${work}/${lane_rel}" <<EOF
index_image: quay.io/redhat-pending/openshift----redhat-operator-index:${ver_slug//-/.}
snapshot_id: preseeded-snapshot
from_index: registry-proxy.engineering.redhat.com/rh-osbs/iib-pub-pending:${ver_slug//-/.}
fbc_fragment: quay.io/redhat-user-workloads/cnv-fbc-tenant/${ver_slug}/${ver_slug}@sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
channel: ${channel}
hco_bundle_registry_by_sha: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9@sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
hco_bundle_registry_by_tag: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9:${remote_ver}
hco_bundle_version: ${remote_ver}
hco_bundle_url: quay.io/openshift-virtualization/konflux-builds/${ver_slug}/hco-bundle-registry-rhel9:${remote_ver}
minorVersion: ${remote_ver%%-*}
rhelVersion: rhel9
version: ${ver_slug}
releasePlan: stage
freightName: preseeded-snapshot
freightID: null
prNumber: null
firstRelease: false
EOF
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" add "${lane_rel}"
  GIT_AUTHOR_DATE="2026-11-26T12:00:00Z" GIT_COMMITTER_DATE="2026-11-26T12:00:00Z" \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" -c user.name="seed" -c user.email="seed@redhat.com" \
    commit -q -m "Pre-seed payload ${remote_ver}"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" push -q origin main
  rm -rf "${work}"
}

write_snapshot_fixture() {
  local snap_name="$1" app="$2" comp="$3" fbc_frag="$4" git_url="$5" git_rev="$6"
  jq -n \
    --arg name "${snap_name}" \
    --arg app "${app}" \
    --arg comp "${comp}" \
    --arg img "${fbc_frag}" \
    --arg url "${git_url}" \
    --arg rev "${git_rev}" \
    '{
      apiVersion: "appstudio.redhat.com/v1alpha1",
      kind: "Snapshot",
      metadata: {name: $name, namespace: "cnv-fbc-tenant"},
      spec: {
        application: $app,
        components: [{
          name: $comp,
          containerImage: $img,
          source: {git: {url: $url, revision: $rev}}
        }]
      }
    }' > "${SANDBOX}/fixture-snapshot.json"
}

# artifacts_mode: keyed | component_fallback | keyed_empty_with_comp_fallback | scalar_parent_with_comp_fallback | flat_object | empty | null_val | nested_map | single_key_map | single_item_array
# attempts_mode:  none | timeout_attempts | empty_attempts
write_release_fixtures() {
  local rel_name="$1" snap_name="$2" rp_id="$3" cnv_ver="$4" managed_status="$5"
  local index_img="$6" artifacts_mode="${7:-keyed}" attempts_mode="${8:-none}"
  local cond_msg="${9:-Managed pipeline processed}"

  python3 - "${SANDBOX}/fixture-releases-list.json" \
    "${rel_name}" "${snap_name}" "${rp_id}" "${cnv_ver}" "${managed_status}" \
    "${index_img}" "${artifacts_mode}" "${attempts_mode}" "${cond_msg}" <<'PYEOF'
import json, sys

(out_path, rel_name, snap_name, rp_id, cnv_ver, managed_status,
 index_img, artifacts_mode, attempts_mode, cond_msg) = sys.argv[1:11]

if artifacts_mode == "keyed":
    artifacts = {"index_image": {cnv_ver: {"index_image": index_img}}}
elif artifacts_mode == "component_fallback":
    artifacts = {"components": [{"name": f"cnv-fbc-{cnv_ver.replace('.', '-')}", "index_image": index_img}]}
elif artifacts_mode == "keyed_empty_with_comp_fallback":
    artifacts = {
        "index_image": {cnv_ver: {"index_image": ""}},
        "components": [{"name": f"cnv-fbc-{cnv_ver.replace('.', '-')}", "index_image": index_img}],
    }
elif artifacts_mode == "scalar_parent_with_comp_fallback":
    artifacts = {
        "index_image": "not-an-object",
        "components": [{"name": f"cnv-fbc-{cnv_ver.replace('.', '-')}", "index_image": index_img}],
    }
elif artifacts_mode == "flat_object":
    artifacts = {"index_image": {"index_image": index_img}}
elif artifacts_mode == "empty":
    artifacts = {}
elif artifacts_mode == "null_val":
    artifacts = {"index_image": {cnv_ver: {"index_image": None}}}
elif artifacts_mode == "nested_map":
    artifacts = {"index_image": {cnv_ver: {"index_image": {"nested_a": "x", "nested_b": "y"}}}}
elif artifacts_mode == "single_key_map":
    artifacts = {"index_image": {cnv_ver: {"index_image": {"nested": "val"}}}}
elif artifacts_mode == "single_item_array":
    artifacts = {"index_image": {cnv_ver: {"index_image": ["quay.io/foo:bar"]}}}
else:
    artifacts = {}

attempts = []
if attempts_mode == "timeout_attempts":
    attempts = [
        {
            "pipelineRun": "rhtap-releng-tenant/managed-qw6lp",
            "failureReason": "PipelineRunTimeout",
            "lastTask": "add-fbc-contribution-to-index-image",
            "lastStep": "add-fbc-contribution",
        },
        {
            "pipelineRun": "rhtap-releng-tenant/managed-jkf8k",
            "failureReason": "PipelineRunTimeout",
            "lastTask": "add-fbc-contribution-to-index-image",
            "lastStep": "add-fbc-contribution",
        },
    ]

older_rel = {
    "apiVersion": "appstudio.redhat.com/v1alpha1",
    "kind": "Release",
    "metadata": {
        "name": rel_name + "-older",
        "namespace": "cnv-fbc-tenant",
        "creationTimestamp": "2026-11-20T08:00:00Z",
    },
    "spec": {"snapshot": snap_name, "releasePlan": rp_id},
    "status": {
        "conditions": [{"type": "ManagedPipelineProcessed", "status": "False", "reason": "Old", "message": "stale older release"}],
        "artifacts": {},
    },
}

target_rel = {
    "apiVersion": "appstudio.redhat.com/v1alpha1",
    "kind": "Release",
    "metadata": {
        "name": rel_name,
        "namespace": "cnv-fbc-tenant",
        "creationTimestamp": "2026-11-26T12:40:14Z",
    },
    "spec": {"snapshot": snap_name, "releasePlan": rp_id},
    "status": {
        "conditions": [
            {
                "type": "ManagedPipelineProcessed",
                "status": managed_status,
                "reason": "Succeeded" if managed_status == "True" else "Failed",
                "message": cond_msg,
            }
        ],
        "artifacts": artifacts,
    },
}
if attempts:
    target_rel["status"]["managedPipelineAttempts"] = attempts

unrelated_newer_rel = {
    "apiVersion": "appstudio.redhat.com/v1alpha1",
    "kind": "Release",
    "metadata": {
        "name": "unrelated-other-rp-release",
        "namespace": "cnv-fbc-tenant",
        "creationTimestamp": "2026-11-29T23:59:59Z",
    },
    "spec": {"snapshot": snap_name, "releasePlan": "other-unrelated-releaseplan"},
    "status": {"conditions": [{"type": "ManagedPipelineProcessed", "status": "True"}]},
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump({"apiVersion": "appstudio.redhat.com/v1alpha1", "kind": "List", "items": [older_rel, target_rel, unrelated_newer_rel]}, f)
PYEOF
}

write_default_smartsheet_fixtures() {
  cat > "${SANDBOX}/fixture-smartsheet-columns.json" <<'EOF'
{
  "data": [
    {"id": 1001, "title": "Name"},
    {"id": 9999, "title": "Name"},
    {"id": 1002, "title": "BundleID"},
    {"id": 1003, "title": "FBC Stage"},
    {"id": 1004, "title": "FBC Stage Run"},
    {"id": 1005, "title": "FBC Stage Channel"},
    {"id": 1006, "title": "FBC Prod"},
    {"id": 1007, "title": "FBC Prod Run"},
    {"id": 1008, "title": "FBC Prod Channel"},
    {"id": 1009, "title": "Candidate Prod"},
    {"id": 1010, "title": "Candidate Prod Date"},
    {"id": 1011, "title": "Stable Prod"},
    {"id": 1012, "title": "Stable Prod Date"}
  ]
}
EOF

  cat > "${SANDBOX}/fixture-smartsheet-sheet.json" <<'EOF'
{
  "id": 777000,
  "rows": [
    {"id": 2001, "parentId": null, "cells": [{"columnId": 1001, "value": "v4.21"}]},
    {"id": 3001, "parentId": 2001, "cells": [{"columnId": 1001, "value": "hco-bundle-registry"}]},
    {"id": 4001, "parentId": 3001, "cells": [{"columnId": 1002, "value": "v4.21.29.rhel9-9"}, {"columnId": 1003, "value": "Failed"}]},
    {"id": 4091, "parentId": 3001, "cells": [{"columnId": 1002, "value": "v4.21.30.rhel9-1"}]},
    {"id": 4092, "parentId": 3001, "cells": [{"columnId": 1002, "value": "v4.21.30.rhel9-1"}]},
    {"id": 4099, "parentId": 3001, "cells": [{"columnId": 1002, "value": "v4.21.99.rhel9-1"}]},

    {"id": 2002, "parentId": null, "cells": [{"columnId": 1001, "value": "v5.0"}]},
    {"id": 3002, "parentId": 2002, "cells": [{"columnId": 1001, "value": "hco-bundle-registry"}]},
    {"id": 4011, "parentId": 3002, "cells": [{"columnId": 1002, "value": "v5.0.0.rhel9-119"}]},
    {"id": 4012, "parentId": 3002, "cells": [{"columnId": 1002, "value": "v5.0.0-1"}]},

    {"id": 2003, "parentId": null, "cells": [{"columnId": 1001, "value": "v5.99"}]},
    {"id": 3003, "parentId": 2003, "cells": [{"columnId": 1001, "value": "hco-bundle-registry"}]},
    {"id": 4021, "parentId": 3003, "cells": [{"columnId": 1002, "value": "v5.99.0.rhel10-3"}]},

    {"id": 2004, "parentId": null, "cells": [{"columnId": 1001, "value": "v4.20"}]},
    {"id": 3004, "parentId": 2004, "cells": [{"columnId": 1001, "value": "hco-bundle-registry"}]},
    {"id": 4031, "parentId": 3004, "cells": [{"columnId": 1002, "value": "v4.20.8.rhel9-47"}]},

    {"id": 2005, "parentId": null, "cells": [{"columnId": 1001, "value": "v4.12"}]},
    {"id": 3005, "parentId": 2005, "cells": [{"columnId": 1001, "value": "hco-bundle-registry"}]},
    {"id": 4041, "parentId": 3005, "cells": [{"columnId": 1002, "value": "v4.12.39-9"}]},

    {"id": 2006, "parentId": null, "cells": [{"columnId": 1001, "value": "v4.99"}]},
    {"id": 3006, "parentId": 2006, "cells": [{"columnId": 1001, "value": "hco-bundle-registry"}]},
    {"id": 4051, "parentId": 3006, "cells": [{"columnId": 1002, "value": "v4.99.0-12"}]},
    {"id": 4052, "parentId": 3006, "cells": [{"columnId": 1002, "value": "v4.99.0.rhel9-2559"}]}
  ]
}
EOF
}

synthesize_taskrun_list_from_results() {
  local pr_name="$1" cond_msg="${2-step-get-info exited with code 1}" empty_results="${3:-false}" leading_pod_cond="${4:-false}"
  python3 - "${TEKTON_RESULTS_DIR}" "${SANDBOX}/fixture-taskruns.json" "${pr_name}" "${cond_msg}" "${empty_results}" "${leading_pod_cond}" <<'PYEOF'
import json, os, sys

res_dir, out_path, pr_name, cond_msg, empty_results, leading_pod_cond = sys.argv[1:7]
results = []
if empty_results != "true" and os.path.isdir(res_dir):
    for fn in sorted(os.listdir(res_dir)):
        fp = os.path.join(res_dir, fn)
        if os.path.isfile(fp):
            results.append({"name": fn, "value": open(fp, "r", encoding="utf-8").read()})

older_tr = {
    "apiVersion": "tekton.dev/v1",
    "kind": "TaskRun",
    "metadata": {
        "name": f"{pr_name}-get-info-attempt1",
        "namespace": "cnv-fbc-tenant",
        "creationTimestamp": "2026-11-26T12:40:00Z",
    },
    "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "older attempt"}],
        "results": [{"name": "application", "value": "unknown"}],
    },
}

conds = []
if leading_pod_cond == "true":
    conds.append({"type": "PodScheduled", "status": "True", "reason": "Scheduled", "message": "wrong"})
conds.append({"type": "Succeeded", "status": "False", "reason": "Failed", "message": cond_msg})

latest_tr = {
    "apiVersion": "tekton.dev/v1",
    "kind": "TaskRun",
    "metadata": {
        "name": f"{pr_name}-get-info",
        "namespace": "cnv-fbc-tenant",
        "creationTimestamp": "2026-11-26T12:41:00Z",
    },
    "status": {
        "conditions": conds,
        "results": results,
    },
}

with open(out_path, "w", encoding="utf-8") as f:
    json.dump({"apiVersion": "tekton.dev/v1", "kind": "List", "items": [older_tr, latest_tr]}, f)
PYEOF
}
