ARG ELIXIR=1.20.4-erlang-29.1.2-debian-trixie-20261027-slim
ARG DEBIAN=trixie-20261027-slim

FROM hexpm/elixir:${ELIXIR} AS build
RUN apt-get update -qq && apt-get install -y --no-install-recommends build-essential ca-certificates git
WORKDIR /app
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod && mix deps.compile && mix assets.setup

COPY priv priv
COPY lib lib
COPY assets assets
RUN mix compile --warnings-as-errors && mix assets.deploy

COPY config/runtime.exs config/
RUN mix release

FROM debian:${DEBIAN}
RUN apt-get update -qq \
    && apt-get install -y --no-install-recommends ca-certificates curl libncurses6 libstdc++6 openssl \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV LANG=C.UTF-8 PHX_SERVER=true PORT=3000
COPY --from=build --chown=1000:1000 /app/_build/prod/rel/sure ./
USER 1000:1000
EXPOSE 3000
CMD ["sh", "-c", "bin/sure eval Sure.Release.migrate && exec bin/sure start"]
