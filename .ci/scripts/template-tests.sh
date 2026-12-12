#!/usr/bin/env bash
# Template tests for the Portainer Helm chart.
# Run from the repo root: bash .ci/scripts/template-tests.sh
set -euo pipefail

CHART="charts/portainer"
fail=0

check() {
  local desc="$1" pattern="$2" output="$3"
  if ! echo "$output" | grep -q "$pattern"; then
    echo "FAIL [$desc]: expected '$pattern' not found"
    fail=1
  else
    echo "PASS [$desc]"
  fi
}

absent() {
  local desc="$1" pattern="$2" output="$3"
  if echo "$output" | grep -q "$pattern"; then
    echo "FAIL [$desc]: unexpected '$pattern' found"
    fail=1
  else
    echo "PASS [$desc]"
  fi
}

vol_consistent() {
  local desc="$1" name="$2" output="$3"
  [[ $(echo "$output" | grep -c "name: ${name}$") -ge 2 ]] \
    && echo "PASS [volume consistency: $desc]" \
    || { echo "FAIL [volume consistency: $desc]: name mismatch between volumes and volumeMounts"; fail=1; }
}

# probe <name> <output>: one probe block flattened to a single line,
# e.g. "failureThreshold: 30 periodSeconds: 10 httpGet: path: / port: 9443 scheme: HTTPS"
probe() {
  echo "$2" | awk -v p="$1:" '
    $1 == p { f = 1; ind = index($0, p); next }
    f && match($0, /[^ ]/) && RSTART <= ind { f = 0 }
    f { sub(/^ +/, ""); printf "%s ", $0 }'
}

# Default: tunnel-port rendered for NodePort with edgeNodePort set
out=$(helm template portainer "$CHART")
check "default: tunnel-port arg" "\-\-tunnel-port" "$out"

# tls.force: --http-disabled added, HTTP port 9000 removed
out=$(helm template portainer "$CHART" --set tls.force=true)
check  "tls.force: --http-disabled arg"    "\-\-http-disabled"  "$out"
absent "tls.force: no containerPort 9000"  "containerPort: 9000" "$out"

# tls.existingSecret: cert args and volume mount
out=$(helm template portainer "$CHART" --set tls.existingSecret=my-tls)
check "tls.existingSecret: --tlscert arg"     "\-\-tlscert=/certs/tls.crt" "$out"
check "tls.existingSecret: --tlskey arg"      "\-\-tlskey=/certs/tls.key"  "$out"
check "tls.existingSecret: certs volumeMount" "mountPath: /certs$"         "$out"
vol_consistent "certs" "certs" "$out"

# mtls.existingSecret: mtls args and volume mount
out=$(helm template portainer "$CHART" --set mtls.existingSecret=my-mtls)
check "mtls: --mtlscacert arg"      "\-\-mtlscacert="        "$out"
check "mtls: --mtlscert arg"        "\-\-mtlscert="          "$out"
check "mtls: --mtlskey arg"         "\-\-mtlskey="           "$out"
check "mtls: mtlscerts volumeMount" "mountPath: /certs/mtls" "$out"
vol_consistent "mtlscerts" "mtlscerts" "$out"

# adminPassword.existingSecret: arg, volume, and volumeMount
out=$(helm template portainer "$CHART" --set adminPassword.existingSecret=my-pw)
check "adminPassword: --admin-password-file arg" "\-\-admin-password-file=/run/portainer/admin-password" "$out"
check "adminPassword: volume present"            "name: admin-password"                                  "$out"
check "adminPassword: volumeMount mountPath"     "mountPath: /run/portainer/admin-password"              "$out"
vol_consistent "admin-password" "admin-password" "$out"

# dbEncryption CE: portainer-key volume, CE mountPath
out=$(helm template portainer "$CHART" --set dbEncryption.existingSecret=my-key)
check "dbEncryption CE: portainer-key volume" "name: portainer-key"               "$out"
check "dbEncryption CE: CE mountPath"         "mountPath: /run/secrets/portainer" "$out"
vol_consistent "portainer-key" "portainer-key" "$out"

# dbEncryption EE: EE mountPath
out=$(helm template portainer "$CHART" \
  --set enterpriseEdition.enabled=true \
  --set dbEncryption.existingSecret=my-key)
check "dbEncryption EE: EE mountPath" "mountPath: /run/portainer/portainer" "$out"

# trusted_origins: --trusted-origins arg
out=$(helm template portainer "$CHART" \
  --set trusted_origins.enabled=true \
  --set trusted_origins.domains=portainer.example.com)
check "trusted_origins: --trusted-origins arg" "\-\-trusted-origins=" "$out"

# feature.flags: flag values rendered in args
out=$(helm template portainer "$CHART" --set "feature.flags={--feat-one}")
check "feature.flags: flag in args" "feat-one" "$out"

# extraEnv: env vars rendered on the container
out=$(helm template portainer "$CHART" \
  --set "extraEnv[0].name=MY_VAR" \
  --set "extraEnv[0].value=hello")
check "extraEnv: env var name rendered" "MY_VAR" "$out"

# persistence.enabled=false: no data volume or volumeMount
out=$(helm template portainer "$CHART" --set persistence.enabled=false)
absent "persistence disabled: no data volume"      "name: data$"       "$out"
absent "persistence disabled: no data volumeMount" "mountPath: /data$" "$out"

# localMgmt=false: no serviceAccountName on the pod
out=$(helm template portainer "$CHART" --set localMgmt=false)
absent "localMgmt disabled: no serviceAccountName" "serviceAccountName" "$out"

# service.type=ClusterIP: no nodePort fields rendered
out=$(helm template portainer "$CHART" --set service.type=ClusterIP)
absent "ClusterIP: no nodePort fields" "nodePort:" "$out"

# ingress.enabled=true: Ingress resource present
out=$(helm template portainer "$CHART" --set ingress.enabled=true)
check "ingress enabled: Ingress resource" "kind: Ingress" "$out"

# Ingress backends must use configured service ports for both API variants.
out=$(helm template portainer "$CHART" --show-only templates/ingress.yaml \
  --set "ingress.hosts[0].paths[0].path=/" \
  --set ingress.enabled=true,service.httpPort=8080)
check "ingress HTTP: custom service port" "number: 8080" "$out"
absent "ingress HTTP: no hard-coded port" "number: 9000" "$out"

out=$(helm template portainer "$CHART" --show-only templates/ingress.yaml \
  --set "ingress.hosts[0].paths[0].path=/" \
  --set ingress.enabled=true,tls.force=true,service.httpsPort=8443)
check "ingress HTTPS: custom service port" "number: 8443" "$out"
absent "ingress HTTPS: no hard-coded port" "number: 9443" "$out"

out=$(helm template portainer "$CHART" --kube-version 1.19.0 --show-only templates/ingress.yaml \
  --set "ingress.hosts[0].paths[0].path=/" \
  --set ingress.enabled=true,service.httpPort=8080)
check "ingress legacy HTTP: custom service port" "servicePort: 8080" "$out"
absent "ingress legacy HTTP: no hard-coded port" "servicePort: 9000" "$out"

out=$(helm template portainer "$CHART" --kube-version 1.19.0 --show-only templates/ingress.yaml \
  --set "ingress.hosts[0].paths[0].path=/" \
  --set ingress.enabled=true,tls.force=true,service.httpsPort=8443)
check "ingress legacy HTTPS: custom service port" "servicePort: 8443" "$out"
absent "ingress legacy HTTPS: no hard-coded port" "servicePort: 9443" "$out"

# EE image selection: enterpriseEdition.enabled=true must use the EE image
out=$(helm template portainer "$CHART" --set enterpriseEdition.enabled=true)
check  "EE enabled: EE image used"  "portainer-ee" "$out"
absent "EE enabled: CE image absent" "portainer-ce" "$out"

# tls.force + tls.existingSecret combined: both --http-disabled and --tlscert present
out=$(helm template portainer "$CHART" \
  --set tls.force=true \
  --set tls.existingSecret=my-tls)
check "tls combined: --http-disabled arg" "\-\-http-disabled"          "$out"
check "tls combined: --tlscert arg"       "\-\-tlscert=/certs/tls.crt" "$out"

# Full TLS stack: tls.force + cert secret + mTLS all together
out=$(helm template portainer "$CHART" \
  --set tls.force=true \
  --set tls.existingSecret=my-tls \
  --set mtls.existingSecret=my-mtls)
check  "full TLS stack: --http-disabled"       "\-\-http-disabled"   "$out"
check  "full TLS stack: --tlscert"             "\-\-tlscert="        "$out"
check  "full TLS stack: --mtlscacert"          "\-\-mtlscacert="     "$out"
absent "full TLS stack: no containerPort 9000" "containerPort: 9000" "$out"
vol_consistent "certs"     "certs"     "$out"
vol_consistent "mtlscerts" "mtlscerts" "$out"

# Full security stack: every secret-backed feature enabled at once
out=$(helm template portainer "$CHART" \
  --set tls.existingSecret=my-tls \
  --set mtls.existingSecret=my-mtls \
  --set adminPassword.existingSecret=my-pw \
  --set dbEncryption.existingSecret=my-key)
check "full security stack: --tlscert"             "\-\-tlscert="                      "$out"
check "full security stack: --mtlscacert"          "\-\-mtlscacert="                   "$out"
check "full security stack: --admin-password-file" "\-\-admin-password-file="          "$out"
check "full security stack: portainer-key volume"  "name: portainer-key"               "$out"
check "full security stack: CE mountPath"          "mountPath: /run/secrets/portainer" "$out"
vol_consistent "certs"          "certs"          "$out"
vol_consistent "mtlscerts"      "mtlscerts"      "$out"
vol_consistent "admin-password" "admin-password" "$out"
vol_consistent "portainer-key"  "portainer-key"  "$out"

# EE full stack: EE image + dbEncryption + adminPassword + tls.force
out=$(helm template portainer "$CHART" \
  --set enterpriseEdition.enabled=true \
  --set dbEncryption.existingSecret=my-key \
  --set adminPassword.existingSecret=my-pw \
  --set tls.force=true)
check  "EE full stack: EE image"              "portainer-ee"                        "$out"
absent "EE full stack: no CE image"           "portainer-ce"                        "$out"
check  "EE full stack: EE dbEncryption path"  "mountPath: /run/portainer/portainer" "$out"
check  "EE full stack: --http-disabled"       "\-\-http-disabled"                   "$out"
check  "EE full stack: --admin-password-file" "\-\-admin-password-file="            "$out"

# Combined extras: feature flags + trusted_origins + extraEnv together
out=$(helm template portainer "$CHART" \
  --set "feature.flags={--feat-one,--feat-two}" \
  --set trusted_origins.enabled=true \
  --set trusted_origins.domains=portainer.example.com \
  --set "extraEnv[0].name=MY_VAR" \
  --set "extraEnv[0].value=hello")
check "combined extras: feat-one flag"     "feat-one"             "$out"
check "combined extras: feat-two flag"     "feat-two"             "$out"
check "combined extras: --trusted-origins" "\-\-trusted-origins=" "$out"
check "combined extras: extraEnv MY_VAR"   "MY_VAR"               "$out"

# Probes: all three use the same port/scheme; startup and readiness timing
https="port: 9443 scheme: HTTPS"
http="port: 9000 scheme: HTTP"
probe_cases=(
  "default CE tag|$https|"
  "tls.force|$https|--set tls.force=true"
  "CE latest|$https|--set image.tag=latest"
  "CE 2.6.0|$http|--set image.tag=2.6.0"
  "CE develop|$http|--set image.tag=develop"
  "EE default tag|$https|--set enterpriseEdition.enabled=true"
  "EE 2.7.0|$http|--set enterpriseEdition.enabled=true --set enterpriseEdition.image.tag=2.7.0"
  "EE develop + tls.force|$https|--set enterpriseEdition.enabled=true --set enterpriseEdition.image.tag=develop --set tls.force=true"
)
for c in "${probe_cases[@]}"; do
  IFS='|' read -r name want args <<< "$c"
  # shellcheck disable=SC2086
  out=$(helm template portainer "$CHART" $args)
  for p in startupProbe readinessProbe livenessProbe; do
    check "probes $name: $p $want" "$want" "$(probe "$p" "$out")"
  done
done
out=$(helm template portainer "$CHART")
check "probes: startup 10 s x 30" "failureThreshold: 30 periodSeconds: 10 " "$(probe startupProbe "$out")"
check "probes: readiness no delay, every 10 s" "initialDelaySeconds: 0 periodSeconds: 10 " "$(probe readinessProbe "$out")"

exit $fail
