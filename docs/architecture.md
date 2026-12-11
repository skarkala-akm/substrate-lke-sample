# Architecture

This page explains what the sample builds and what each part does. For setup steps, see the
[README](../README.md).

## The big picture

The sample has three layers:

1. **Terraform** creates the Akamai Cloud resources: the cluster, the snapshot bucket, and Argo CD.
2. **Argo CD** installs Substrate into the cluster from the `substrate/` folder of this repo, and
   keeps it in sync with Git.
3. **Substrate** runs the actors: AI agents, each in its own gVisor sandbox.

```mermaid
flowchart TB
  subgraph akamai["Akamai Cloud (created by Terraform)"]
    bucket[("Object Storage bucket<br/>actor snapshots")]
    subgraph lke["LKE cluster"]
      argo["Argo CD"]
      subgraph ate["ate-system namespace (installed by Argo CD)"]
        api["ate-api-server"]
        pg[("postgres")]
        ctrl["ate-controller"]
        idp["ate-idp-server"]
        router["atenet-router"]
        egress["atenet-egress"]
        atelet["atelet<br/>(one per node)"]
        workers["gVisor workers<br/>(run the actors)"]
      end
      pcc["pod-certificate-controller"]
      client["sample client"]
    end
  end
  git["this repo<br/>(substrate/)"] --> argo --> ate
  api --> pg
  api --> atelet --> workers
  client --> router --> workers
  workers --> egress --> internet((internet))
  atelet <--> bucket
  api <--> bucket
```

## What each part does

### Created by Terraform (`terraform/`)

| Part | What it does |
|---|---|
| LKE cluster | Kubernetes 1.37, three `g6-standard-4` nodes |
| Object Storage bucket | Stores actor snapshots (`<name>-snapshots`) |
| Bucket access key | Saved in the cluster as the Secret `ate-system/ate-objectstore-s3`, so it never goes into Git |
| Argo CD | Installed with Helm |
| `substrate` Application | Tells Argo CD to install `substrate/` from your repo and keep it in sync |

### Installed by Argo CD (`substrate/`)

| Part | What it does |
|---|---|
| **ate-api-server** | Substrate's API. `kubectl ate` talks to it. It stores state in postgres and decides which worker runs each actor. |
| **postgres** | The API server's database, on a 10 Gi block storage volume |
| **ate-controller** | Watches Substrate's Kubernetes resources (such as the `WorkerPool`) and creates the workers |
| **atelet** | An agent on every node. The API server calls it to start, suspend and restore actors on that node. It saves and loads snapshots in the bucket. |
| **gVisor workers** | The pods that actually run the actors, each in a gVisor sandbox. This sample has one pool of two workers (`WorkerPool sample`). |
| **atenet-router** | The front door for calls to actors. It checks the caller's certificate and sends the call to the right actor. |
| **atenet-egress** | The only way out to the internet for actors. It allows only the hostnames in each actor's egress policy. |
| **ate-idp-server** | Publishes the keys that others can use to check tokens issued to actors |
| **pod-certificate-controller** | Signs the certificates that pods use to prove who they are |
| **sample client** | A pod in the `sample-client` namespace that calls actors through the router |

## How it works

- [system-flow.md](system-flow.md) explains what the system does on its own: install order,
  identity, the actor lifecycle, how a call reaches an actor, egress, and teardown.
- [user-flows.md](user-flows.md) lists the tasks you do, step by step.

## Security model, in short

- **Identity by certificate.** Pods get short-lived certificates from the
  pod-certificate-controller. The router, postgres and the API server use these certificates to
  check who is calling. Postgres has no passwords.
- **Network policies.** By default nothing can reach pods in `ate-system`. Each component
  accepts only the connections it needs.
- **Sandboxes.** Actors run in gVisor, so they are isolated from the node.
- **Egress allow-list.** Actors can reach only the hostnames you list.

Limits of this sample: `kubectl ate` uses one shared admin identity, and the cluster's API is open
to the internet behind a token. Tighten both before real use (see the README).
