# UK government card spending: a self-updating PostgreSQL pipeline

Every UK government department publishes what it buys on payment cards, each in its own format. This project finds
those files on GOV.UK, turns 7,529 of them into one clean PostgreSQL database of 2.1 million purchases, and adds new
ones every Monday without a person touching it.

**[See the results](https://elliottcollardd-ui.github.io/uk-government-card-spending/)** ·
[download the finished database](https://github.com/elliottcollardd-ui/uk-government-card-spending/releases/tag/data) (restore it with `pg_restore`)

```mermaid
flowchart LR
  A[GOV.UK<br>search and content API] -->|list of files| B{new or<br>changed?}
  B -->|no| Z[skip]
  B -->|yes| C[Python: download,<br>read cells as text]
  C --> D[(raw schema<br>append only)]
  D --> E[12 SQL steps:<br>find tables, read dates and amounts,<br>name sellers, remove repeats]
  E --> F{looks<br>misread?}
  F -->|yes| G[held back,<br>GitHub issue opened]
  F -->|no| H{tests<br>pass?}
  H -->|no| I[stop: old data stays]
  H -->|yes| J[(published database:<br>changed rows only,<br>one transaction)]
  H -->|yes| K[results page]
```

Python only fetches files and copies their cells. Every cleaning decision is SQL that you can read in `sql/`.

## What makes the data hard

- About 60 publishers, 20 years, CSV, XLS, XLSX, ODS and PDF, with headings, column orders and date styles that change from month to month.
- Dates in day-first and month-first order, sometimes in the same file. Amounts stored as dates. Two columns with swapped headings.
- The same purchase published twice: whole files republished, monthly and quarterly versions, travel lines repeated in a second report.
- Files titled "card spending" that hold something else, such as an accounts ledger or a staffing table.
- One seller written hundreds of ways, or hidden behind PayPal.

## Decisions worth knowing about

**Only new files are loaded, but everything is cleaned again.** Downloading and reading is the slow part, so it is done
once per file. The SQL runs over all rows each time (about 5 minutes) because seller names and repeats depend on the whole
history: a new file can reveal that an old one was a duplicate, and an improved rule should reach old rows too.

**Ids never move.** A purchase's id comes from its file, sheet and row, and a seller's id from its name. That is why the
published copy can be updated by comparing row by row and sending only the differences.

**Odd files wait for a person.** A new file is held back if its publisher is unknown, no known headings are found, or a
fifth of its lines or dates cannot be trusted. Replaying the 400 newest files as new arrivals held back 1:
a file titled August 2026 in which most purchases are dated October 2025.

**If GOV.UK returns a short list, the run stops** instead of treating thousands of files as withdrawn.

**A gap is never published.** The first run on GitHub was refused 112 of 7,529 downloads for asking too fast, and every test still
passed, because each test only looked at the files that had arrived. Comparing the result with a copy built elsewhere showed the gap. The
downloader now waits as long as GOV.UK tells it to, and the run stops if files are missing.

**People are left out.** Some departments left cardholder names in their files, or wrote "training for" and a full name. Name columns are
never loaded into the finished tables, and a description that names a person is replaced with "[hidden: names a person]" (its category still
comes from the full text). The rule looks for first names, titles and initials, so it can miss an unusual name. Sellers keep the
name the department published, including people who trade under their own name. The raw rows are kept encrypted between runs.

## Does it work?

Tests run against a real PostgreSQL server, never a mock.

| Question | Test |
|---|---|
| Is every raw row accounted for? | each line is kept, rejected with a reason, or a repeat of a kept one, and the pounds add up |
| Do amounts match the source? | 1.6 million plain-number cells compared using PostgreSQL's own number type, not the cleaning function |
| Do totals match the publishers'? | 159 totals printed in the files: 155 within 5p, 4 explained in the test |
| Is loading in steps the same as loading at once? | row for row, on 19 awkward real files at every push (`tests/test_incremental.sh`), and once by hand on all 7,529 files |
| Does a second run change anything? | no |

Categories are the weakest part. Two AI raters each labelled 300 random purchases without seeing the answers.
The database had the same category for 89% and 90% of them, or 92% and 93% if a rater's second choice counts. No person has
checked a sample. The lines rated all had a seller or a description; the other 30% have neither, so they rest on the bank's
own category or stay "not classified".

## Run it

Needs PostgreSQL 16, Python 3.11 or later and about 10 GB of disk.

    pip install -r requirements.txt
    createdb -T template0 -E UTF8 --locale=C.UTF-8 gpc && export PGDATABASE=gpc
    ./run.sh first         # the 7,529 files in ingest/sources.csv, each checked against its checksum
    tests/run.sh
    ./run.sh update        # whatever GOV.UK has added since

Then start with `select * from report.transaction limit 20;` or `select * from report.technology_by_year;`.

To publish to another PostgreSQL server, set `PUBLISH_URL` to its connection string and run `python3 publish/publish.py`.
In GitHub, add it as a repository secret with the same name; without it, the weekly run skips that step.

The weekly run also needs a repository secret called `STATE_KEY`, any long password. It locks the raw rows kept for the next run. Without it,
every run loads all files again.

## Where things are

| Path | What it does |
|---|---|
| `ingest/` | list GOV.UK's files, download, read cells |
| `load/` | decide what is new, append it to the raw rows |
| `sql/01` to `sql/12` | the cleaning, in order; `10` sorts out rejected, repeated and held-back lines, `12` holds the views |
| `publish/` | send changed rows to the published database |
| `site/` | the results page |
| `tests/` | the checks above |
| `.github/workflows/` | `checks.yml` on every push, `weekly.yml` on Mondays |

## Limits

- Large contracts are paid by invoice, so this is not total government spending.
- The Ministry of Defence and some others hide seller names, so those lines can only be placed by the bank's category, if given.
- One 2011 line is probably in Colombian pesos and six large Defence credits have no explanation. They are kept and marked in `caution`.

Source: GOV.UK, Open Government Licence v3.0.
