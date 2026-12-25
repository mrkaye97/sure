# Sure

My personal finance app, written with Elixir and Phoenix LiveView. It replaces my
Rails fork of [Sure](https://github.com/we-promise/sure), whose last version here is
commit `a93a45265`. All database access is raw SQL.

Sure is itself a fork of [Maybe Finance](https://github.com/maybe-finance/maybe). This
app is not affiliated with or endorsed by Maybe Finance Inc. or the Sure project.
"Maybe" is a trademark of Maybe Finance Inc.

## Development

Postgres 18 runs in the `sure-postgres` container on port 5433, with a copy of
the production database in `sure_dev`.

```sh
docker start sure-postgres
mix setup
mix ecto.migrate
mix phx.server
```

Then open http://localhost:4000 and sign in with your usual email and password.

`mix test` creates its own database from `priv/repo/structure.sql`.

## Syncing with banks

Every six hours, and when you press "Sync now" on the Banks page, `Sure.Sync` asks
the banks for new transactions, gets holdings and prices, and updates balances,
transfers, rules and bills. It runs again five minutes later, because banks take a
moment to answer.

A sync only works on what changed. Code that changes an entry, bank holding or price
calls `Sure.AccountHistory.changed_on/2`, and only the days from then on are calculated
again. Rules run on new and changed transactions, or on all of them after a rule
changed.

Syncing is off unless `SYNC_ENABLED=true` is set. Turn it on in one place only, and
never next to a Rails app that still syncs. It needs `PLAID_CLIENT_ID` and
`PLAID_SECRET`, and the encryption keys below.

## Production

`docker build -t sure .` makes an image that listens on port 3000, updates the
database when it starts, and answers on `/up` when it's healthy. It reads the same
variables as the Rails app did:

- `DB_HOST`, `DB_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`
- `APP_DOMAIN`, `SECRET_KEY_BASE`
- `ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY` and
  `ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT`. These must be the original values,
  or signing in and syncing stop working.

## License

[AGPLv3](LICENSE).
