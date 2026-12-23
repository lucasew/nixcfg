# syntax=docker/dockerfile:1

FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive \
    HOME=/user \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PATH=/user/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    SHELL=/bin/bash

RUN apt-get -o Acquire::Retries=5 update \
    && apt-get -o Acquire::Retries=5 install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        dbus \
        dconf-cli \
        git \
    && rm -rf /var/lib/apt/lists/* \
    && userdel -r ubuntu \
    && groupadd --gid 1000 user \
    && useradd --uid 1000 --gid user --home-dir /user --create-home --shell /bin/bash user

USER 1000:1000
WORKDIR /user

COPY --chown=1000:1000 . /user/.dotfiles

# Install modot, resolve sources and apply the dotfiles once. The lockfile is
# kept in the image so the applied templates and pre-warmed tools match it.
RUN --mount=type=secret,id=github_token,required=false,uid=1000,gid=1000 \
    export GITHUB_TOKEN="${GITHUB_TOKEN:-$(cat /run/secrets/github_token 2>/dev/null || true)}" \
    && for attempt in 1 2 3; do \
        if dbus-run-session -- bash /user/.dotfiles/setup home apply; then \
            break; \
        fi; \
        if [ "$attempt" -eq 3 ]; then exit 1; fi; \
        echo "home apply attempt $attempt failed, retrying" >&2; \
        sleep 3; \
    done

# Download every lazy tool now so runtime shims are offline-ready. uv comes
# from modot's lazy_tools and provides the managed Python used by the script.
RUN --mount=type=secret,id=github_token,required=false,uid=1000,gid=1000 \
    export GITHUB_TOKEN="${GITHUB_TOKEN:-$(cat /run/secrets/github_token 2>/dev/null || true)}" \
    && uv python install 3.13 \
    && uv run --no-project --python 3.13 python /user/.dotfiles/docker/prewarm-lazy-tools.py \
    && find "$HOME/.local/share/modot" -type d -name '*.download' -prune -exec rm -rf {} + \
    && rm -rf /tmp/*

CMD ["bash", "-l"]
