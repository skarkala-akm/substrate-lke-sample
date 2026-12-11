# User flows

This page lists the common tasks, step by step, grouped by who does them. For what happens
behind each step, see [system-flow.md](system-flow.md).

| Who | Tasks |
|---|---|
| **Operator:** runs the cluster | [Deploy](#deploy-the-sample) · [Check health](#check-that-everything-is-healthy) · [Change settings](#change-settings) · [Let a new client call actors](#let-a-new-client-call-actors) · [Update Substrate](#update-substrate) · [Speed up image downloads](#speed-up-image-downloads) · [Tear down](#tear-down) |
| **Actor developer:** builds actors | [Run the example](#run-the-example-actor) · [Create your own actor](#create-your-own-actor) · [Let an actor reach a website](#let-an-actor-reach-a-website) |
| **Client developer:** calls actors | [Call an actor](#call-an-actor) |

All commands assume you're in the repo root, with `export KUBECONFIG=$PWD/terraform/kubeconfig`.

---

## Operator

### Deploy the sample

```mermaid
flowchart LR
  a["fork the repo<br/>(if you'll change it)"] --> b["check<br/>settings.yaml"] --> c["terraform apply"] --> d["wait for<br/>Synced Healthy"]
```

1. If you'll change anything, fork this repo. Argo CD installs from Git, not from your machine.
2. Check `substrate/settings.yaml`. The defaults work for `name = "substrate-sample"` in `sg-sin-2`.
3. Create everything:
   ```bash
   cd terraform
   terraform init
   terraform apply                                   # this repo
   terraform apply -var repo_url=<your fork's URL>   # or your fork
   ```
4. Wait 20–25 minutes for Substrate to install:
   ```bash
   kubectl -n argocd get application substrate -w
   ```

If you used a different name or region, run `terraform output settings`, copy the values into
`substrate/settings.yaml`, then commit and push. Argo CD picks up the change on its own.

### Check that everything is healthy

```bash
kubectl -n argocd get application substrate   # want: Synced  Healthy
kubectl -n ate-system get pods                # all Running (a few restarts are normal)
kubectl -n ate-system get workerpool          # the 'sample' pool
```

If the Application stays `Progressing` for a long time, the usual cause is a slow image download:

```bash
kubectl -n ate-system get events --sort-by=.lastTimestamp | tail -20
```

### Change settings

Everything under `substrate/` comes from Git, so changes go through Git:

```mermaid
flowchart LR
  a["edit a file<br/>in substrate/"] --> b["commit and push"] --> c["Argo CD<br/>applies it"]
```

1. Edit the file (for example `substrate/settings.yaml`, or the worker pool size in
   `substrate/config.yaml`).
2. Commit and push to the branch Argo CD watches (`main` by default).
3. Watch Argo CD apply it: `kubectl -n argocd get application substrate -w`.

Don't use `kubectl edit` on Substrate's resources. Argo CD will change them back.

### Let a new client call actors

A client is any pod that calls actors through the router, such as a chat front end or an agent
gateway. Use `substrate/client.yaml` as the model.

1. **Give the client its own namespace and service account.** Its SPIFFE ID is
   `spiffe://cluster.local/ns/<namespace>/sa/<service account>`.
2. **Mount a pod certificate and the trust bundle** into the client's pod, with the same
   `projected` volume as in `client.yaml`.
3. **Add the SPIFFE ID to the router's allow-list** in `substrate/kustomization.yaml`. Find the
   `--ingress-allowed-spiffe-ids=` flag and add the ID, separated by a comma:
   ```yaml
   value: --ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/sample-client/sa/router-client,spiffe://cluster.local/ns/<namespace>/sa/<service account>
   ```
4. **If the client also calls Substrate's API**, label its namespace `ate.dev/api-access: "true"`.
   The network policy only lets the API be reached from namespaces with this label.
5. Commit and push.

### Update Substrate

1. Check out the new Substrate release.
2. In `substrate/render.sh`, update the version (`V=`) and the image digests for that release.
3. Run it:
   ```bash
   substrate/render.sh <path to the substrate checkout>
   ```
4. Review the changes in `substrate/upstream/` (`git diff`). Check that the patches in
   `kustomization.yaml` still apply.
5. Commit and push. Argo CD rolls it out.

### Speed up image downloads

Downloading images from `ghcr.io` is the slowest part of the install.

1. Copy Substrate's images to a registry close to your cluster. Keep the same digests.
2. In `substrate/render.sh`, set `R=` to your registry.
3. Run `render.sh` as in [Update Substrate](#update-substrate), then commit and push.

### Tear down

```bash
./teardown.sh                 # asks before terraform destroy
./teardown.sh -auto-approve   # doesn't ask
```

This removes the database volume and the snapshots first, then runs `terraform destroy`. See
[system-flow.md](system-flow.md#8-teardown) for why.

---

## Actor developer

You need `kubectl-ate` v1.0.1 on your `PATH`. It reaches the API by port-forward, as the shared
`ate-client` admin identity.

### Run the example actor

```bash
examples/probe/run.sh
```

The script:
1. creates the atespace `demo` (a namespace for actors),
2. creates the template `probe` from `examples/probe/template.yaml`,
3. waits for its golden snapshot,
4. creates the actor `probe-1` and its egress policy,
5. suspends the actor, then calls it twice: once cold (it wakes from its snapshot) and once warm.

It's safe to run again. It skips what already exists.

### Create your own actor

```mermaid
flowchart LR
  a["atespace"] --> b["template"] --> c["wait for the<br/>golden snapshot"] --> d["actor"] --> e["egress policy"] --> f["call it"]
```

1. **Write a template**, starting from `examples/probe/template.yaml`. Your actor must:
   - use a **public** image (the cluster has no registry credentials),
   - listen on **port 80** (the router's default),
   - answer a **wakeup probe** (an HTTP path that returns 200 when it's ready),
   - set `workerSelector` to `workload: sample`, so it runs in the sample's worker pool.
2. **Create an atespace** (once):
   ```bash
   kubectl ate create atespace <atespace>
   ```
3. **Create the template:**
   ```bash
   kubectl ate create actor-template -f my-template.yaml
   ```
4. **Wait for the golden snapshot.** This is done when the template has a golden tag:
   ```bash
   kubectl ate get actor-template <template> -a <atespace> -o json \
     | jq -r '.status.goldenSnapshotStatus.goldenTag.name // empty'
   ```
5. **Create an actor** from the template:
   ```bash
   kubectl ate create actor <actor> --template <template> -a <atespace>
   ```
6. **Give it an egress policy**, if it needs the internet. See the next section.
7. **Call it.** See [Call an actor](#call-an-actor).

To put an actor to sleep: `kubectl ate suspend actor <actor> -a <atespace>`. The next call wakes
it. For other commands, run `kubectl ate --help`.

### Let an actor reach a website

By default an actor can't reach any website. To allow some:

1. Write an egress policy that lists the hostnames, like `examples/probe/egress.yaml`:
   ```yaml
   rules:
   - tls_passthrough:
       hostnames: [api.github.com, pypi.org]
       ports: {numbers: [443]}
   ```
2. Create it for the actor:
   ```bash
   kubectl ate create egress-policy <actor> -a <atespace> -f egress.yaml
   ```

Any hostname not on the list won't resolve inside the actor.

---

## Client developer

### Call an actor

Your client must run in the cluster and be on the router's allow-list (see
[Let a new client call actors](#let-a-new-client-call-actors)).

Send an HTTPS request to the router, with:

- **the router's CA** to check the server (`ca.crt` in the projected volume),
- **your pod certificate** as the client certificate (`credential-bundle.pem`),
- **the `ate-target-actor` header** set to `<atespace>/<actor>`.

From the sample client:

```bash
kubectl -n sample-client exec deploy/router-client -- curl -sS \
  --cacert /var/run/ate/ca.crt \
  --cert /var/run/ate/credential-bundle.pem --key /var/run/ate/credential-bundle.pem \
  -H "ate-target-actor: demo/probe-1" \
  https://atenet-router.ate-system.svc/
```

The path after the router's address (here `/`) goes to the actor. If the actor is asleep, the
first call takes a second or two longer while it wakes.
