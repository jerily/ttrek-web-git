# ttrek-web-git

Private Tcl 9.1 background service for reading Git repositories in safe interpreters. It uses tgit2 0.5.0 with libgit2, HTTPS, and local bare repositories. There are no HTTP routes or Git hosting API dependencies. The safe `persist` command stores repository records in the application database. S3 or a host-supplied object store holds the Git snapshots.

## Bind a job

Install the native extension and the dependencies in `ttrek.json`. The trusted launcher owns the cache directory, grants, repository policy and storage client. The following example restores the previous publication and runs the supplied registry consumer. Supply a trusted `publish` command that applies one batch to your catalog and an app persistence broker that permits the job to read and write `git_repositories`. Include [sql/git.json](sql/git.json) in the app schema before running it. The host owns transaction boundaries.

```tcl
package require ttrek-web-git 0.3.0
package require ttrek-web-adapters 0.2.0

# Configure process-wide libgit2 bounds once before starting workers.
::tgit2::limits 5000 20000 16777216

proc update_catalog {bucket persistBroker publish} {
    set root [file tempdir]
    set child [interp create -safe]
    set service {}
    try {
        set service [::ttrek::web::git::create -directory $root -scope catalog \
            -repositories {registry https://github.com/jerily/ttrek-registry} \
            -bucket $bucket -prefix snapshots -s3-options {region us-east-1}]
        set grants {load-repo clone sync diff read-dir read-file save-repo}
        interp eval $child {namespace eval ::persist {}}
        ::ttrek::web::adapters::install_persist $child
        ::ttrek::web::adapters::bind_persist $child $persistBroker
        ::ttrek::web::adapters::install_aliases $child [$service bindings $grants $child]
        interp alias $child json {} ::ttrek::web::core::safe_interp_json
        interp alias $child publish {} {*}$publish
        set dir [::ttrek::web::core::directory ttrek-web-git]
        set f [open [file join $dir examples registry.tcl]]
        try {interp eval $child [read $f]} finally {close $f}
        return [interp eval $child {::registry::refresh publish}]
    } finally {
        interp delete $child
        if {$service ne {}} {$service destroy}
        file delete -force $root
    }
}
```

In an existing host that uses `::ttrek::web::adapters::install` and `bind_request`, pass `$service bindings $grants $child` in the invocation’s command dictionary. These adapters already install and bind `persist`. Create bindings separately for each child. You can omit the child when neither save nor load is granted. It uses the manifest-declared handler through `::ttrek::web::adapters::registered_command`. The host supplies its normal child limits and worker deadline. Give a read-only handler just the inspection commands. Use an isolated directory and stable scope for each application and environment.

## Private HTTPS access

The host can pin `-repositories [dict create catalog $url]` and pass `-credentials [dict create catalog [list $username $token]]` to `create`. Use a read-only credential limited to the approved repositories. Credentials require an exact repository mapping. Each fetch rechecks the mapping and answers at most one HTTPS password challenge for the original URL. Anonymous reads require no credential. Never put secrets in URLs, interpreter bindings, command arguments in the child, or log messages.

For a setup check, validate the address with `::ttrek::web::git::default_remote $url` for the default policy, create a temporary bare repository, and call `::tgit2::probe_https $repo $url pair`, where the local variable `pair` holds the username and token. An empty variable name requests anonymous access. The probe checks the advertised default branch. A publicly readable server may skip authentication.

## Safe command

| Call | Result |
| --- | --- |
| `git availability` | Returns 1 when the host grants this check on a bound service. |
| `git clone name ?-depth n? ?-branch branch?` | Clone the exact URL pinned for this name. |
| `git list` | Sorted names in this local scope that pass the current policy. |
| `git init name` | New bare repository on main with an empty commit. |
| `git clone url name ?-depth n? ?-branch branch?` | Status of a new bare repository. Defaults to the remote default branch and depth 1. |
| `git status name` | Dictionary with name, url, branch, depth, bare, shallow, current and previous. |
| `git sync name` | Fetch the tracked branch and follow its tip even after a history rewrite. Returns branch, previous, current and changed. |
| `git fetch name ref ?-depth n?` | Download a branch, tag or server-supported full commit ID without advancing HEAD. Returns ref and id. |
| `git branches name`, `git tags name` | Names available locally. |
| `git log name ?-ref ref? ?-limit n?` | List of id, time (epoch seconds) and summary dictionaries. Defaults to HEAD and 20. |
| `git diff name from to ?-patch?` | List of status and path dictionaries, or a unified patch. Renames appear as deletion and addition. |
| `git read-file name path ?-ref ref? ?-binary?` | UTF-8 text or raw bytes of a regular file. |
| `git read-dir name ?path? ?-ref ref? ?-recursive?` | Entries with path relative to the requested tree, type, id and numeric mode. Types include file, directory, link and submodule. |
| `git save-repo name` | Upload a snapshot, upsert its repository record through `persist`, and return status. |
| `git load-repo name` | Read the repository record through `persist` and restore its verified snapshot into a fresh name. Only an absent row returns an empty result. |

Use full commit IDs, HEAD, fetched names or qualified refs. A short branch name selects the local branch first and then its fetched counterpart. Use `refs/remotes/origin/main` for the fetched tip of main and `refs/tags/main` for a tag of the same name. Tags are stored at the commit they resolve to. The previous tip survives an unchanged sync. A diff compares trees directly. Request other revisions with fetch before comparing them. The service never follows symlinks or submodules, checks out a worktree, executes files, or pushes changes.

## Repository records

The logical table `git_repositories` has a unique key on `repo_scope` and `repo_name`. The host sets the scope. The row contains the URL, branch, depth, current and previous commit IDs, snapshot SHA-256, byte length and save time in epoch seconds. The command calls the same safe interpreter’s `persist db_execute` once per save or load. The app broker supplies the connection, prefix and permissions. A standalone host can provision the table once with `::tpersist::db_apply_schema $db [file join $dir sql git.json] -additive true`.

A save uploads the snapshot to a digest-specific key before the database upsert. If the upload fails, the row stays unchanged. If the write fails or the app rolls back, the previous row still points to its original snapshot. A load selects by scope and name, checks current policy and size, then downloads and verifies the exact object. Treat `TTREK GIT PERSIST` (database), `STORAGE` (transfer) and `INVALID` (mismatch or corruption) as failures. Keep old and unreferenced objects until a maintenance job can safely remove them after outstanding transactions and readers finish.

### Upgrading from 0.1.0

Install the schema and pass the child when creating bindings. To preserve an existing baseline, load it with 0.1.0 into a private cache, keep that directory, then run `git save-repo name` with 0.2.0 or later using the same scope and cache. Alternatively start fresh with a new clone and a full import. A legacy S3 object alone does not count as a saved database record.

## Policy and storage

* `-directory` and `-scope` are required. Keep this directory private to the service. Identifiers start with an ASCII letter or digit and use up to 63 letters, digits, dots, hyphens or underscores.
* `-allowed-domains` defaults to `{github.com}`. Override it with exact hostnames. An empty list disables network repositories. Supply an HTTPS owner/repository URL without credentials, port, query or fragment. Off-site redirects and Git URL rewriting are disabled.
* `-repositories` defaults to `*`. A dictionary restricts names to exact URLs. An empty URL grants a local-only name. Empty dictionaries deny all repositories.
* `-bucket` enables the S3 provider. Pass a borrowed `-s3` client or set `-s3-options` for an owned pure-tcl-aws-s3 client. That dictionary accepts a region, credentials provider and an S3-compatible endpoint. Only the host controls those settings. Scope credentials to the chosen object prefix.
* The default key is `git/<scope>/<name>/<sha256>.gitpack`. Change `git` with `-prefix`. Use a trusted store. SHA-256 detects corruption. The object contains a versioned manifest, remote identity, tracked branch, depth, shallow boundaries, direct references and their reachable Git objects. Configuration, credentials, hooks, indexes and arbitrary files are excluded. Load validates policy and reconstructs and verifies a new repository before publishing it locally.
* Alternatively pass `-storage $commandPrefix`. The host implements `get key` returning bytes and `put key bytes` atomically replacing one object. Raise errors on failures. No S3 client is created.
* The defaults for `-max-repositories`, `-max-depth`, `-max-entries`, `-max-file-bytes`, `-max-repository-bytes` and `-timeout` are 10, 100, 10000, 1048576, 104857600 and 30 seconds. Limits apply to packed storage, entries, file and patch output and transfer progress. Set process socket limits at startup and a job deadline for blocking operations. The S3 client buffers one object. Use bounded, trusted storage and size the worker accordingly.
* Commands sharing a local scope take an exclusive lock. A busy scope returns `TTREK GIT BUSY`. Use one publisher at a time per scope and repository name. The last committed save selects the active snapshot. Coordinate independent workers in the host.

The example sends a dictionary with previous, current, full, upserts and withdrawals. Upserts map package/version paths to recipe JSON, referenced scripts and patch bytes. Script and patch changes trigger a refresh even when the JSON is unchanged. The path determines the catalog identity. A full batch enumerates every version. Incremental batches withdraw only explicitly removed versions. Apply batches idempotently. When possible, commit catalog writes and the repository record together. Otherwise commit catalog changes first and allow a fresh job to replay the batch after a failed save.

## Tests

Run `make test` with the dependencies and `tpersist-sqlite` on TCLLIBPATH. Test fixtures use the Git CLI to construct local history. `make test-s3` uses Python 3 to run a loopback S3 fixture and two independent Tcl processes sharing a SQLite database. `make test-live` also reads the public registry over Git HTTPS, restores a historical baseline, syncs the live branch, and verifies both recipe additions and a patch-only update. No live storage credentials are used.
