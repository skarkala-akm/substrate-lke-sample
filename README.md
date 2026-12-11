# Agent Substrate on Akamai Cloud (LKE), with Argo CD

A sample that runs [Agent Substrate](https://github.com/agent-substrate/substrate) v1.0.1 on LKE
(Linode Kubernetes Engine) 1.37, with gVisor sandboxes. Argo CD installs it from this repository,
in place of the `ate-setup` installer, and actor snapshots go to Akamai Object Storage.

One `terraform apply` builds the cluster, the snapshot bucket and Argo CD. Argo CD then installs
Substrate. An example actor shows wake from snapshot, routing by pod certificate, and egress by
hostname.

```mermaid
flowchart LR
  subgraph tf["terraform apply"]
    lke["LKE 1.37<br/>3 nodes"]
    bucket[("Object Storage<br/>snapshots")]
    argo["Argo CD"]
  end
  repo["this repo<br/>substrate/"] -->|syncs| argo
  argo -->|installs| sub
  subgraph sub["Substrate (ate-system)"]
    api["ate-api-server"]
    router["atenet-router"]
    egress["atenet-egress"]
    workers["gVisor workers<br/>actors"]
  end
  client["your client<br/>(pod certificate)"] -->|mTLS, ate-target-actor| router --> workers
  workers -->|allowed hostnames only| egress --> internet((internet))
  workers <-->|snapshots| bucket
```

## What you need

- An Akamai Cloud account and a personal access token with Kubernetes, Object Storage and Linodes
  read/write (`export LINODE_TOKEN=...`).
- Terraform ≥ 1.9, `kubectl`, `helm`, `jq`, [`uv`](https://docs.astral.sh/uv/) (for the teardown), and
  [`kubectl-ate` v1.0.1](https://github.com/agent-substrate/substrate/releases/tag/v1.0.1) on your `PATH`.
- A fork of this repository if you change anything: Argo CD installs from `repo_url`.

**Cost:** three `g6-standard-4` nodes (about $0.22 an hour), a 10 GB volume and an Object Storage
bucket; the LKE control plane is free. Run `./teardown.sh` when you're done.

## Run it

1. **Settings.** In `substrate/settings.yaml`, set the snapshot bucket (`<name>-snapshots`) and its
   S3 endpoint for your region. The defaults match `name = "substrate-sample"` in `sg-sin-2`; for any
   other name or region, use `terraform output settings` after step 2, then commit and push.
2. **Build.** About 5 minutes:

   ```bash
   cd terraform
   terraform init
   terraform apply -var repo_url=https://github.com/<you>/<your-fork>
   export KUBECONFIG=$PWD/kubeconfig
   ```

   If Terraform says it can't configure the Kubernetes or Helm provider, create the cluster first
   with `terraform apply -target=linode_lke_cluster.this`, then run `terraform apply` again.
3. **Wait for Substrate.** Argo CD syncs in waves, then reports `Synced Healthy`. That took 20–25
   minutes in `sg-sin-2`, most of it pulling images from `ghcr.io` (see Notes):

   ```bash
   kubectl -n argocd get application substrate -w
   ```

   Pods restart a few times while their certificates are issued and the API server waits for its
   database. That is expected.
4. **Run an actor:**

   ```bash
   examples/probe/run.sh
   ```

   You'll see the actor wake from its snapshot (a cold call took 0.7–2.6 s in testing, a warm one
   under 0.1 s, plus the actor's own calls out). `api.github.com`
   and `pypi.org` answer, and `example.com` doesn't resolve, because the policy doesn't allow it.
5. **Tear down:** `./teardown.sh`. Deleting an LKE cluster leaves its volumes behind, and a bucket
   must be empty to delete. So the script first deletes the database's claim (its volume goes with
   it) and the snapshots, then runs `terraform destroy`.

## What's in it

| Path | What |
|---|---|
| `terraform/` | The cluster, the bucket and its key (as the Secret `ate-system/ate-objectstore-s3`), Argo CD, and the `substrate` Application (chart `argocd-apps`) |
| `substrate/upstream/` | Substrate v1.0.1's install manifests, vendored by `render.sh` with images pinned by digest |
| `substrate/bootstrap/` | Two Argo CD sync hooks for what `ate-setup` does imperatively: the CA and JWT pools (created only if missing), and the database's schema and users |
| `substrate/config.yaml` | The settings `ate-setup` would write, and a gVisor `WorkerPool` |
| `substrate/settings.yaml` | Your bucket and S3 endpoint |
| `substrate/client.yaml` | A client whose pod certificate is on the router's allow-list |
| `substrate/kustomization.yaml` | Sync waves, and the changes for LKE |
| `examples/probe/` | An actor template, its egress policy, and `run.sh` |

**The changes from Substrate's GKE install:**
- No GKE pieces: no monitoring `PodMonitoring` resource, and no image credential provider on `atelet`, so actor images must be public.
- S3 snapshots on Akamai Object Storage.
- A 10 Gi database volume on `linode-block-storage`.
- The API server's authentication trusts LKE's service-account issuer (`https://kubernetes.default.svc.cluster.local`).
- The router admits the sample client's SPIFFE ID. Add your own clients' IDs in `kustomization.yaml`.

## Notes

- **Kubernetes 1.37 is required:** Substrate's identities use `PodCertificateRequest` and
  `ClusterTrustBundle`, which LKE 1.37 serves at `certificates.k8s.io/v1`. Earlier versions need
  feature gates that LKE doesn't let you set.
- **gVisor only.** MicroVM sandboxes need `/dev/kvm`, which LKE nodes don't offer.
- **`kubectl ate`** reaches the API by port-forward and acts as the shared `ate-client` identity,
  the bootstrap owner. Before any real use, give people their own identities
  ([authorization](https://github.com/agent-substrate/substrate/blob/v1.0.1/docs/guides/authorization.md)).
- **Image pulls are the slow part.** From `sg-sin-2`, one of Substrate's images took 8 minutes to
  pull from `ghcr.io`. To install faster, copy the images to a registry near the cluster, keeping
  their digests, and set `R=` in `substrate/render.sh` to it.
- **Telemetry:** components try to export OpenTelemetry to GKE's collector and log warnings. Point
  `upstream/ate-otel-config.yaml` at your own collector.
- **The control plane's API is open to the internet,** behind its token. For anything beyond a
  trial, set an LKE control-plane ACL.
- **To update Substrate:** run `substrate/render.sh <substrate checkout>` with that release's
  digests, then review the diff.

## License

Apache-2.0 ([LICENSE](LICENSE)). `substrate/upstream/` is from Agent Substrate (Apache-2.0, the
Agent Substrate Authors).
