#!/usr/bin/env python3
# Argo CD repo-creds secrets from SSM Parameter Store via the instance role; stdlib only (no aws cli on the image).
import datetime
import hashlib
import hmac
import json
import subprocess
import sys
import time
import urllib.error
import urllib.request

SPEC = "/etc/argocd-repo-creds.json"
IMDS = "http://169.254.169.254/latest"
ATTEMPTS = 60
DELAY = 30


def imds(path, token):
    req = urllib.request.Request(f"{IMDS}/{path}", headers={"X-aws-ec2-metadata-token": token})
    with urllib.request.urlopen(req, timeout=5) as resp:
        return resp.read().decode()


def role_credentials():
    req = urllib.request.Request(f"{IMDS}/api/token", method="PUT", headers={"X-aws-ec2-metadata-token-ttl-seconds": "300"})
    with urllib.request.urlopen(req, timeout=5) as resp:
        token = resp.read().decode()
    role = imds("meta-data/iam/security-credentials/", token).split()[0]
    return json.loads(imds(f"meta-data/iam/security-credentials/{role}", token))


def hmac_sha256(key, msg):
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def get_parameter(name, region, dns_suffix, creds):
    # SigV4 signed AmazonSSM.GetParameter (AWS JSON 1.1 protocol)
    host = f"ssm.{region}.{dns_suffix}"
    body = json.dumps({"Name": name, "WithDecryption": True}).encode()
    now = datetime.datetime.now(datetime.timezone.utc)
    amz_date, day = now.strftime("%Y%m%dT%H%M%SZ"), now.strftime("%Y%m%d")
    headers = {
        "content-type": "application/x-amz-json-1.1",
        "host": host,
        "x-amz-date": amz_date,
        "x-amz-target": "AmazonSSM.GetParameter",
    }
    if creds.get("Token"):
        headers["x-amz-security-token"] = creds["Token"]
    signed_headers = ";".join(sorted(headers))
    canonical_request = "\n".join([
        "POST", "/", "",
        *(f"{k}:{headers[k]}" for k in sorted(headers)), "",
        signed_headers, hashlib.sha256(body).hexdigest(),
    ])
    scope = f"{day}/{region}/ssm/aws4_request"
    string_to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canonical_request.encode()).hexdigest()])
    key = ("AWS4" + creds["SecretAccessKey"]).encode()
    for part in (day, region, "ssm", "aws4_request"):
        key = hmac_sha256(key, part)
    signature = hmac.new(key, string_to_sign.encode(), hashlib.sha256).hexdigest()
    headers["authorization"] = (
        f"AWS4-HMAC-SHA256 Credential={creds['AccessKeyId']}/{scope}, SignedHeaders={signed_headers}, Signature={signature}"
    )
    req = urllib.request.Request(f"https://{host}/", data=body, method="POST", headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return json.loads(resp.read())["Parameter"]["Value"]
    except urllib.error.HTTPError as e:
        # error bodies never contain the value
        raise RuntimeError(f"GetParameter {name}: HTTP {e.code} {e.read().decode(errors='replace')}") from None


def kubectl(*args, data=None):
    try:
        subprocess.run(["k3s", "kubectl", *args], input=data, capture_output=True, check=True)
    except subprocess.CalledProcessError as e:
        raise RuntimeError(f"kubectl {args[0]}: {e.stderr.decode(errors='replace').strip()}") from None


def apply_all(spec):
    kubectl("get", "--raw=/readyz")
    namespace = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": spec["namespace"]}}
    kubectl("apply", "-f", "-", data=json.dumps(namespace).encode())
    creds = role_credentials()
    for name, c in sorted(spec["credentials"].items()):
        value = get_parameter(c["parameter"], spec["region"], spec["dns_suffix"], creds)
        secret = {
            "apiVersion": "v1",
            "kind": "Secret",
            "metadata": {
                "name": name,
                "namespace": spec["namespace"],
                "labels": {"argocd.argoproj.io/secret-type": "repo-creds"},
            },
            "type": "Opaque",
            "stringData": {**c["fields"], c["secret_field"]: value},
        }
        # via stdin: never on disk or argv
        kubectl("apply", "-f", "-", data=json.dumps(secret).encode())
        print(f"applied repo-creds secret {spec['namespace']}/{name} from {c['parameter']}", flush=True)


def main():
    with open(SPEC) as f:
        spec = json.load(f)
    # retried: k3s api, role policy and network may not be ready yet
    for attempt in range(1, ATTEMPTS + 1):
        try:
            apply_all(spec)
            return 0
        except Exception as e:  # noqa: BLE001 - every failure is retried, the last one is reported
            print(f"attempt {attempt}/{ATTEMPTS}: {e}", file=sys.stderr, flush=True)
            time.sleep(DELAY)
    print("repo-creds secrets were not applied", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
