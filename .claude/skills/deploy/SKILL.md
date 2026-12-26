---
name: deploy
description: Build the Sure image, push it to Docker Hub and deploy it to the Raspberry Pi. Use when asked to deploy, ship or release this app, or to roll a deploy back.
---

# Deploy Sure

The Pi pulls its own deploys. Every minute it checks `main` of the private `me` repo
(`../me`) and applies new commits. The image is pinned by tag and digest in
`../me/pi/compose.yaml`, so **pushing an image deploys nothing; pushing the commit to
`me` does**. Every commit to `me` must be signed, or the Pi refuses it.

Being asked to deploy covers pushing the image and that one commit to `me`. It
doesn't cover committing or pushing in this repo.

## 1. Check what's going out

- Deploy `origin/main`. If there are uncommitted or unpushed changes, say so and ask.
- Find the live version: `grep mrkaye97/sure ../me/pi/compose.yaml`. The next tag is
  one higher (`elixir-9` → `elixir-10`). Never reuse a tag.
- Look for new files in `priv/repo/migrations` since the last deploy. If there are
  any, also follow "With migrations" below.
- Syncs run at 00:00, 06:00, 12:00 and 18:00 UTC, with a follow-up 5 minutes later.
  Don't deploy during one.

## 2. Test and build

Build from a clean export, so nothing uncommitted gets in. The Pi is arm64.

```sh
mix format --check-formatted && mix test

DIR=$(mktemp -d) && git archive origin/main | tar -x -C "$DIR"
docker build --platform linux/arm64 -t mrkaye97/sure:elixir-N "$DIR"
docker push mrkaye97/sure:elixir-N    # prints the digest
```

## 3. Deploy

In `../me`: pull, set the `sure-web` image to `mrkaye97/sure:elixir-N@sha256:<digest>`,
check that the diff is that one line, then commit as `sure: elixir-N, <what changed>`
and push.

## 4. Check

It takes one to two minutes. On the Pi, in `~/me/pi`:

```sh
sudo docker compose ps sure-web                  # the new tag, and (healthy)
sudo docker compose logs --since 5m sure-web     # no [error]
tail /srv/pi/status/deploy/deploy.log            # says why, if nothing happened
```

Then check that the public `/sign-in` page returns 200. The domain is `APP_DOMAIN` in
`../me/pi/sure/.env`.

## With migrations

The container runs migrations when it starts, before the app. They only go up, so the
way back is a backup.

1. **Rehearse on the Pi, on a copy of the live database.** Create `sure_rehearsal`
   owned by `sure`, and fill it with
   `pg_dump -U postgres -Fc sure | pg_restore -U postgres -d sure_rehearsal`. Put the new
   image in an override file, then run only the migration:

   ```sh
   sudo docker compose -f compose.yaml -f new.yaml run --rm --no-deps -T \
     -e POSTGRES_DB=sure_rehearsal sure-web bin/sure eval Sure.Release.migrate
   ```

   Compare counts and totals before and after. Don't start the app itself on the copy:
   it would sync with Plaid and move the banks' positions.
2. **Stop the app and back up**, right before pushing to `me`:

   ```sh
   sudo docker compose stop sure-web
   umask 077
   sudo docker compose exec -T postgres pg_dump -U postgres -Fc sure > ~/sure-before-elixir-N.dump
   ```

   Copy it to `~/sure-backups` on the Mac and compare checksums before going on.
3. After the deploy, check that every new version is in `ecto_schema_migrations`, repeat
   the comparison on the live database, and drop `sure_rehearsal`.

## Roll back

- **Without migrations:** put the previous image line back in `../me/pi/compose.yaml`,
  commit and push.
- **With migrations:** the old app can't read the new schema. Stop `sure-web`, restore the
  backup, then put the previous image back. Restoring loses everything since the backup,
  so ask first.

## Watch out for

- `ssh pi` uses the home network. Elsewhere, go through Tailscale: pass the Pi's address
  from `tailscale status` as `-o HostName=…`, and keep host key checking on.
- `docker` on the Pi needs `sudo`.
- `docker compose exec` and `run` read stdin, and swallow the rest of a script that's
  piped to `ssh`. Copy the script over and run it with `</dev/null`.
- Never print the values in `/srv/pi/secrets/sure.env`, or real financial data.
- `SECRET_KEY_BASE` encrypts the bank tokens. If it changes, every bank has to be added
  again.
- This repo is public. Keep addresses, domains and secrets out of it.
