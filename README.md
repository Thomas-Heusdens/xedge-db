# xEdge-databank

PostgreSQL-databank met historische voetbaluitslagen, statistieken en odds van 8 Europese
competities (seizoenen 2019/20 tot 2025/26). Project voor het vak Data Management.

> In opbouw.

## Vereisten

- Docker met Docker Compose
- Een bash-shell (op Windows: Git Bash)

## Starten

```bash
cp .env.example .env        # kies daarna een eigen wachtwoord in .env
docker compose up -d --wait
./scripts/reset_db.sh       # bouwt de databank vanaf nul op (wist alle data)
```

Verbinden met de databank:

```bash
docker compose exec db psql -U postgres -d xedge
```

## Testen

```bash
./scripts/run_tests.sh      # voert alle bestanden in tests/ uit
```

Elke test draait in een transactie die wordt teruggedraaid, dus er blijft geen testdata achter.

## Structuur

| Map | Inhoud |
|---|---|
| `sql/` | Genummerde SQL-bestanden, uitgevoerd in volgorde |
| `scripts/` | Scripts om de databank te beheren |
| `tests/` | SQL-tests die controleren of de databank foute data weigert |

## Data

De brondata komt van [football-data.co.uk](https://www.football-data.co.uk/) en zit niet in deze
repository: ze wordt niet herverdeeld.
