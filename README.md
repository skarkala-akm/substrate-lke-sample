# Agent Substrate on Akamai Cloud (LKE)

This sample runs [Agent Substrate](https://github.com/agent-substrate/substrate) v1.0.1 on
Akamai's managed Kubernetes (LKE). Agent Substrate runs AI agents ("actors") in isolated gVisor
sandboxes, and it saves each actor to a snapshot so the actor can sleep and wake up again quickly.

You run one `terraform apply`. It creates:

- a Kubernetes cluster (LKE 1.37, 3 nodes),
- an Object Storage bucket for the actor snapshots,
- Argo CD, which then installs Substrate from the `substrate/` folder of this repo.

An example actor then shows three things: it wakes from a snapshot, it is reached through
Substrate's router, and it can only call the websites you allow.

More docs:
- [Architecture](docs/architecture.md): the parts and what each one does.
- [System flow](docs/system-flow.md): what happens behind the scenes, from install to teardown.
- [User flows](docs/user-flows.md): step-by-step tasks, such as adding a client or creating your own actor.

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
  client["your client<br/>(pod certificate)"] -->|mTLS| router --> workers
  workers -->|allowed hostnames only| egress --> internet((internet))
  workers <-->|snapshots| bucket
```

## Before you start

You need:

- **An Akamai Cloud account** and a personal access token with read/write access to Kubernetes,
  Object Storage and Linodes:
  ```bash
  export LINODE_TOKEN=...
  ```
- **These tools:** Terraform 1.9 or later, `kubectl`, `helm`, `jq`, [`uv`](https://docs.astral.sh/uv/)
  (the teardown script uses it), and
  [`kubectl-ate` v1.0.1](https://github.com/agent-substrate/substrate/releases/tag/v1.0.1) on your `PATH`.
- **Your own fork of this repo** if you plan to change anything. Argo CD installs from the repo
  URL you give it, not from your local copy.

**Cost:** about $0.22 an hour for three `g6-standard-4` nodes, plus a 10 GB volume and the bucket.
The LKE control plane is free. Run `./teardown.sh` when you're done.

## Quick start

### 1. Check your settings

Open `substrate/settings.yaml`. It holds the snapshot bucket's name and its S3 endpoint.

- If you keep the defaults (`name = "substrate-sample"`, region `sg-sin-2`), leave the file as it is.
- If you change the name or region, run `terraform output settings` after step 2. Copy the values
  into `settings.yaml`, then commit and push to your fork.

### 2. Create the cluster (about 5 minutes)

```bash
cd terraform
terraform init
terraform apply -var repo_url=https://github.com/<you>/<your-fork>
export KUBECONFIG=$PWD/kubeconfig
```

> If Terraform says it can't configure the Kubernetes or Helm provider, create the cluster first
> and then run the full apply again:
> ```bash
> terraform apply -target=linode_lke_cluster.this
> terraform apply -var repo_url=...
> ```

If you didn't fork, you can leave out `-var repo_url=...`: it defaults to this repo.

### 3. Wait for Substrate to install (about 20–25 minutes)

```bash
kubectl -n argocd get application substrate -w
```

Wait until it shows `Synced` and `Healthy`. Most of the time goes to downloading images.

It's normal for pods to restart a few times during this step. They are waiting for their
certificates and for the database.

### 4. Run the example actor

From the repo root:

```bash
examples/probe/run.sh
```

The script creates the actor, waits for its first snapshot, and then calls it twice:

- **Cold call:** the actor wakes from its snapshot. This took 0.7–2.6 seconds in testing.
- **Warm call:** the actor is already running. This took under 0.1 seconds.
  (Both times also include the actor's own calls to the internet.)

The actor tries three websites. `api.github.com` and `pypi.org` answer. `example.com` fails,
because the actor's egress policy (`examples/probe/egress.yaml`) doesn't allow it.

### 5. Clean up

```bash
./teardown.sh
```

`terraform destroy` alone isn't enough. Deleting an LKE cluster leaves its volumes behind, and a
bucket must be empty before it can be deleted. So the script first removes the database volume and
the snapshots, then runs `terraform destroy`.

## What's in this repo

| Path | What it does |
|---|---|
| `terraform/` | Creates the cluster, the bucket, the bucket's access key (stored as the Secret `ate-system/ate-objectstore-s3`), Argo CD, and the Argo CD app that installs Substrate |
| `substrate/` | Everything Argo CD installs. `kustomization.yaml` ties it together. |
| `substrate/settings.yaml` | **Your settings:** the bucket name and S3 endpoint |
| `substrate/upstream/` | Substrate v1.0.1's own install files, copied in by `render.sh`, with images pinned by digest |
| `substrate/bootstrap/` | One-time setup jobs: create the certificate authorities, and set up the database |
| `substrate/config.yaml` | Substrate's settings and a gVisor worker pool |
| `substrate/client.yaml` | A sample client that is allowed to call the router |
| `examples/probe/` | The example actor, its egress policy, and `run.sh` |
| `teardown.sh` | Deletes everything the sample created |
| `docs/` | Architecture, system flow and user flows |

## Good to know

- **You need Kubernetes 1.37.** Substrate uses Kubernetes pod certificates, and LKE only offers
  these from 1.37 on.
- **Only gVisor sandboxes work.** MicroVM sandboxes need `/dev/kvm`, which LKE nodes don't have.
- **Actor images must be public.** This setup has no private registry credentials.
- **Image downloads are slow.** One image took 8 minutes to download from `ghcr.io` to `sg-sin-2`.
  To speed this up, copy the images to a registry near your cluster (keep the same digests) and
  set `R=` in `substrate/render.sh` to that registry.
- **Telemetry warnings are expected.** Components try to send OpenTelemetry data to a collector
  that doesn't exist here. To fix this, point `substrate/upstream/ate-otel-config.yaml` at your own
  collector.
- **This is not production-ready security:**
  - `kubectl ate` uses one shared admin identity (`ate-client`). Give each person their own identity
    before real use. See Substrate's
    [authorization guide](https://github.com/agent-substrate/substrate/blob/v1.0.1/docs/guides/authorization.md).
  - The cluster's API is reachable from the internet (it still needs a token). Set an LKE
    control-plane ACL for anything beyond a trial.
- **To add your own clients:** add their SPIFFE IDs to the router's allow-list in
  `substrate/kustomization.yaml`.

## How this differs from Substrate's standard (GKE) install

Substrate normally installs with its `ate-setup` tool on Google Kubernetes Engine (GKE). This
sample changes the following:

- Argo CD installs it from Git, in place of `ate-setup`.
- Snapshots go to Akamai Object Storage (S3).
- GKE-only parts are removed: the `PodMonitoring` resource and the image credential provider.
- The database uses a 10 Gi `linode-block-storage` volume.
- The API server trusts LKE's service-account issuer (`https://kubernetes.default.svc.cluster.local`).
- The router allows the sample client's SPIFFE ID.

## Updating Substrate

Run `substrate/render.sh <path to a substrate checkout>` with the new release's image digests,
then review the diff before you commit.

## License

Apache-2.0 ([LICENSE](LICENSE)). `substrate/upstream/` comes from Agent Substrate (Apache-2.0,
the Agent Substrate Authors).
