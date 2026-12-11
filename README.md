# Substrate on LKE, through Argo CD (a throwaway spike)

[Agent Substrate](https://github.com/agent-substrate/substrate) v1.0.1 on Akamai Cloud's LKE 1.37,
gVisor only, installed by Argo CD rather than `ate-setup`. Temporary: deleted after the spike.

- `upstream/`: Substrate's install manifests (Apache-2.0, see `upstream/LICENSE`), vendored by
  `render.sh` with images pinned by digest.
- `bootstrap/`: two Argo CD sync hooks, for what `ate-setup` does imperatively: the CA and JWT pools
  (created only if missing), and the database's schema and users.
- `config.yaml`: the settings `ate-setup` writes, and a worker pool. `client.yaml`: a test client
  with a pod certificate on the router's ingress list.
- `kustomization.yaml`: sync waves and the changes for LKE (no GKE pieces, S3 snapshots on Linode
  Object Storage, a small database volume).
