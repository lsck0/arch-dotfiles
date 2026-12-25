# act alone talks to rootless podman; every other docker client keeps dockerd (programming/docker)
alias act = ^env $"DOCKER_HOST=unix://($env.XDG_RUNTIME_DIR)/podman/podman.sock" act
