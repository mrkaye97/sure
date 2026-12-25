# Sure (personal fork)

My own copy of [Sure](https://github.com/we-promise/sure), a personal finance app, cut down to what I use. Bank connections are through Plaid only, and it's in English only.

Sure is itself a fork of [Maybe Finance](https://github.com/maybe-finance/maybe). This fork is not affiliated with or endorsed by Maybe Finance Inc. or the Sure project. "Maybe" is a trademark of Maybe Finance Inc.

## Run it locally

Needs PostgreSQL, Redis and the Ruby version in `.ruby-version`.

```sh
cp .env.local.example .env.local
bin/setup
bin/dev
```

Then open http://localhost:3000. For demo data, run `rake demo_data:default` and log in as `user@example.com` with `Password1!`.

## Build the image

```sh
docker build --platform linux/arm64 --build-arg BUILD_COMMIT_SHA=$(git rev-parse HEAD) -t mrkaye97/sure:$(git rev-parse --short HEAD) .
```

The container migrates the database when it starts, so back it up first.

## License

[AGPLv3](LICENSE).
