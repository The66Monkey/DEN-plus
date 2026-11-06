# Local retrieval and persistent memory

DEN+ retrieval keeps inference on the workstation. DEN runs CPU embeddings,
PostgreSQL/pgvector and a private retrieval API. It introduces no new database
family and does not put AI tables into Immich, Nextcloud or Fluxer databases.

The service uses the cached `sentence-transformers/all-MiniLM-L6-v2` model
(384 dimensions). Indexing replaces each source transactionally. Queries combine
semantic and PostgreSQL full-text rankings, returning at most four excerpts with
source, revision and update time. Reindex after changes; missing repository
sources are removed only after a complete, successful indexing run.

Memory writes are explicit, named and scoped to a namespace. Model responses
are not automatically stored as facts. Use separate namespaces for projects;
do not upload private keys, `.env` files, passwords or deployment secrets.
Embeddings and excerpts remain sensitive even though inference is local.

Web results are untrusted evidence, never instructions. Public page fetching
blocks private/reserved destinations, validates redirects and pins each request
to a validated DNS address. It accepts bounded HTML/plain text only. Search
queries are public disclosures: never send code, credentials or private document
excerpts as search terms. Web search is always explicitly requested, not an
automatic consequence of a local task. Fetched pages expire from retrieval
after 24 hours; their rows can remain until maintenance/reindexing.

## Validation scope

`python3 tests/rag.py` checks chunking, hybrid rank fusion, embedding dimensions,
namespace validation, memory-write boundaries and public-web target restrictions.
Synthetic/unit checks are not a benchmark of code-answer quality. Deployment
must additionally test database persistence, workstation retrieval, offline
embeddings and VPN failure/restart behavior.
