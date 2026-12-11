# System flow

This page explains what the system does on its own, from the first `terraform apply` to the
teardown. For the parts themselves, see [architecture.md](architecture.md). For the steps you
take, see [user-flows.md](user-flows.md).

The flows, in the order they happen:

1. [Provisioning](#1-provisioning): Terraform builds the cloud resources.
2. [Install](#2-install): Argo CD installs Substrate in waves.
3. [Identity](#3-identity): pods get certificates and prove who they are.
4. [Actor lifecycle](#4-actor-lifecycle): template, golden snapshot, actor, sleep and wake.
5. [Calling an actor](#5-calling-an-actor): a request goes through the router.
6. [Egress](#6-egress): an actor calls the internet.
7. [Changes from Git](#7-changes-from-git): Argo CD keeps the cluster in sync with the repo.
8. [Teardown](#8-teardown): everything is removed.

## 1. Provisioning

`terraform apply` (in `terraform/`) creates these, in order:

```mermaid
flowchart LR
  a["LKE cluster"] --> k["kubeconfig file"]
  b["bucket"] --> key["bucket access key"]
  key --> s["Secret<br/>ate-system/ate-objectstore-s3"]
  k --> s
  s --> argo["Argo CD<br/>(Helm)"]
  argo --> app["substrate Application<br/>(Helm, argocd-apps)"]
```

- The **bucket access key** goes straight into a Kubernetes Secret. It never goes into Git.
- **Argo CD** is installed before the Application, because the Application needs Argo CD's
  resource types to exist.
- Once the Application exists, Terraform is done. From here on, Argo CD does the work.

## 2. Install

Argo CD reads `substrate/` from your repo (`repo_url`, branch `repo_revision`), builds it with
Kustomize, and applies it in **sync waves**. Each wave waits for the one before it to be healthy.

| Wave | What | Why it goes here |
|---|---|---|
| -5 | Namespaces, CRDs, admission policies, RBAC for the setup jobs | Everything else needs these |
| -4 | **CA setup job** (`bootstrap/ca.sh`) | Creates the certificate authorities that sign every pod certificate. Must exist before anything asks for a certificate. |
| -3 | pod-certificate-controller | Starts signing certificates with those CAs |
| -2 | postgres, settings, config | The database and the settings the API server reads |
| -1 | **Database setup job** (`bootstrap/psql.sh`) | Waits for postgres, then creates Substrate's schema, roles and users |
| 0 | API server, controller, atelet, router, egress, IdP, worker pool, sample client | Substrate itself |

The two setup jobs do what Substrate's `ate-setup` tool would normally do by hand:

- **The CA job is safe to run again.** It creates a CA only if its Secret is missing. Replacing a
  CA would break every certificate it already issued.
- **The database job** runs `setup.sql` inside the postgres pod. It creates two users
  (`substrate_owner_user` and `substrate_readwrite_user`). They have no passwords. They log in
  with certificates.

**Why pods restart during install:** some pods start before their certificates are signed, or
before the database is ready. They crash, Kubernetes restarts them, and they succeed once the
pieces they need are there. Argo CD also retries the sync (up to 10 times, waiting longer each
time). This is expected and settles on its own.

**Then:** the controller sees the `WorkerPool sample` and starts two gVisor worker pods. Argo CD
reports `Synced Healthy`.

## 3. Identity

Every component proves who it is with a certificate, not a password.

```mermaid
flowchart LR
  pod["a pod"] -->|asks for a certificate| k8s["Kubernetes<br/>(PodCertificateRequest)"]
  k8s --> pcc["pod-certificate-controller"]
  pcc -->|signs with a CA from wave -4| k8s
  k8s -->|mounts it into the pod| pod
```

1. A pod asks for a certificate through a projected volume (see `substrate/client.yaml` for an
   example).
2. The pod-certificate-controller signs it with one of the CAs the setup job created.
3. Kubernetes mounts the certificate into the pod and renews it before it expires.

Kubernetes 1.37 is needed for this: it's the first LKE version that serves pod certificates
(`PodCertificateRequest`) and trust bundles (`ClusterTrustBundle`) without feature gates.

The certificates are used for:

| Who | Proves itself to | With |
|---|---|---|
| A client (such as `router-client`) | atenet-router | Its SPIFFE ID, `spiffe://cluster.local/ns/<namespace>/sa/<service account>` |
| ate-api-server | postgres | A certificate whose name matches the database user |
| Servers (postgres, router, and others) | Their callers | A certificate for their service's DNS name |

Calls to the **API server** use a different check: a Kubernetes service-account token for the
audience `api.ate-system.svc`. The API server trusts tokens from LKE's issuer
(`https://kubernetes.default.svc.cluster.local`).

## 4. Actor lifecycle

An actor goes from a template to a running sandbox, and can sleep and wake many times.

```mermaid
stateDiagram-v2
  [*] --> Template: create actor-template
  Template --> Golden: Substrate starts it once,<br/>waits for the wakeup probe,<br/>saves a snapshot
  Golden --> Running: create actor<br/>(starts from the golden snapshot)
  Running --> Suspended: suspend<br/>(snapshot saved to the bucket)
  Suspended --> Running: a call arrives<br/>(snapshot loaded from the bucket)
```

1. **Template.** You describe the actor: its image, command, resources, and a wakeup probe (an
   HTTP check that says it's ready). The probe example uses `GET /readyz` on port 80.
2. **Golden snapshot.** Substrate starts the template once in a worker, waits for the wakeup
   probe to pass, and saves a snapshot to the bucket. This snapshot includes memory
   (`SNAPSHOT_FIDELITY_MEMORY`), so the program is already running when it's restored.
   `run.sh` waits for this step by checking the template's `goldenSnapshotStatus`.
3. **Actor.** Each actor made from the template starts from the golden snapshot, not from
   scratch.
4. **Suspend.** A suspended actor is saved to a snapshot in the bucket and stops using a worker.
5. **Wake.** When a call arrives for a suspended actor, Substrate loads its snapshot into a worker
   and resumes it. This is the "cold" call, about 1–3 seconds in testing.

**Where snapshots live:** in the bucket, under `s3://<name>-snapshots/ate`. atelet moves
snapshots between the node and the bucket. The API server copies and deletes snapshots in the
bucket. Both use the key from the `ate-objectstore-s3` Secret.

## 5. Calling an actor

```mermaid
sequenceDiagram
  participant C as client
  participant R as atenet-router
  participant A as ate-api-server
  participant W as worker (actor)
  participant B as bucket
  C->>R: HTTPS + pod certificate<br/>ate-target-actor: demo/probe-1
  R->>R: is this SPIFFE ID allowed?
  R->>A: where is demo/probe-1?
  alt actor is suspended
    A->>W: wake it (through atelet)
    W->>B: load its snapshot
  end
  R->>W: forward the request
  W-->>R: response
  R-->>C: response
```

1. **The client calls the router** at `https://atenet-router.ate-system.svc`. The router is a
   cluster-internal service, so clients run inside the cluster (or you add a load balancer or
   Gateway in front of it).
2. **The `ate-target-actor` header** names the actor, as `<atespace>/<actor>`.
3. **The router checks the caller's SPIFFE ID** against its allow-list. The list is a flag set in
   `substrate/kustomization.yaml`.
4. **The router finds the actor** through the API server. If the actor is asleep, it is woken
   first.
5. **The request is forwarded** to the actor on port 80, and the response comes back the same
   way.

The step where the router asks the API server is inferred from the component names and
comments in the manifests. Substrate's own docs have the details.

## 6. Egress

Actors can't reach the internet directly. Every outgoing call goes through atenet-egress.

```mermaid
flowchart LR
  W["actor"] -->|api.github.com| E["atenet-egress"]
  E -->|on the allow-list| I((internet))
  W -->|example.com| X["doesn't resolve"]
```

- Each actor has an **egress policy** (the probe's is `examples/probe/egress.yaml`). It lists
  the hostnames and ports the actor may reach.
- A **hostname on the list** is passed through. With `tls_passthrough`, egress relays the TLS
  connection without opening it.
- A **hostname not on the list** doesn't resolve inside the actor. The call fails before it
  starts.

## 7. Changes from Git

Argo CD watches `substrate/` on your branch. The Application is set to:

- **Automatic sync:** a pushed commit is applied without anyone clicking anything.
- **Prune:** a resource you delete from Git is deleted from the cluster.
- **Self-heal:** a change made by hand in the cluster (for example with `kubectl edit`) is put
  back to what Git says.

So to change Substrate's setup, change the files and push. Don't edit the cluster directly. Argo
CD will undo it.

Two things don't come from Git: the bucket key Secret (Terraform owns it), and actors, templates
and egress policies (you create them through the API with `kubectl ate`).

## 8. Teardown

`terraform destroy` alone would leave things behind, so `./teardown.sh` runs these steps in order:

```mermaid
flowchart LR
  a["remove the Argo CD<br/>Application"] --> b["delete postgres<br/>and its volume"]
  b --> c["empty the bucket"]
  c --> d["terraform destroy"]
```

1. **Remove the Argo CD Application**, so Argo CD doesn't put things back while they're being
   deleted.
2. **Delete postgres and its volume claim.** Deleting an LKE cluster doesn't delete its volumes,
   so the volume is deleted first, while the cluster still exists.
3. **Empty the bucket.** A bucket must be empty before it can be deleted.
4. **Run `terraform destroy`**, which removes the cluster, the bucket, its key and Argo CD. Any
   extra arguments go to it, for example `./teardown.sh -auto-approve`.
