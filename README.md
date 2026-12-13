# ttrek-web-git

Private Tcl 9.1 background service for reading Git repositories in safe interpreters. It uses tgit2 0.4.0 with libgit2, HTTPS, and local bare repositories. There are no HTTP routes or Git hosting API dependencies. The optional storage provider saves a complete set of selected Git histories for the next worker.

## Bind a job

Install the native extension and the dependencies in `ttrek.json`. The trusted launcher owns the cache directory, grants, repository policy and storage client. The following example restores the previous publication and runs the supplied registry consumer. Supply a trusted `publish` command that applies one batch to your own catalog and returns only after commit.

```tcl
package require ttrek-web-git 0.1.0
package require ttrek-web-adapters 0.2.0

# Configure process-wide libgit2 bounds once before starting workers.
::tgit2::limits 5000 20000 16777216

proc update_catalog {bucket publish} {
    set root [file tempdir]
    set child [interp create -safe]
    set service {}
    try {
        set service [::ttrek::web::git::create -directory $root -scope catalog \
            -repositories {registry https://github.com/jerily/ttrek-registry} \
            -bucket $bucket -prefix snapshots -s3-options {region us-east-1}]
        set grants {load-repo clone sync diff read-dir read-file save-repo}
        ::ttrek::web::adapters::install_aliases $child [$service bindings $grants]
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

For an existing host, merge the result of `$service bindings $grants` into that invocation's command dictionary. It uses the manifest-declared handler through `::ttrek::web::adapters::registered_command`. The host supplies its normal child limits and worker deadline. Give a read-only handler just the inspection commands. Use an isolated directory and stable scope for each application and environment.

## Safe command

| Call | Result |
| --- | --- |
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
| `git save-repo name` | Upload one snapshot and return status. |
| `git load-repo name` | Restore into a fresh local name. Returns status, or an empty result if no snapshot exists. |

Use full commit IDs, HEAD, fetched names or qualified refs. A short branch name selects the local branch first and then its fetched counterpart. Use `refs/remotes/origin/main` for the fetched tip of main and `refs/tags/main` for a tag of the same name. Tags are stored at the commit they resolve to. The previous tip survives an unchanged sync. A diff compares trees directly. Request other revisions with fetch before comparing them. The service never follows symlinks or submodules, checks out a worktree, executes files, or pushes changes.

## Policy and storage

* `-directory` and `-scope` are required. Keep this directory private to the service. Identifiers start with an ASCII letter or digit and use up to 63 letters, digits, dots, hyphens or underscores.
* `-allowed-domains` defaults to `{github.com}`. Override it with exact hostnames. An empty list disables network repositories. Supply an HTTPS owner/repository URL without credentials, port, query or fragment. Off-site redirects and Git URL rewriting are disabled.
* `-repositories` defaults to `*`. A dictionary restricts names to exact URLs. An empty URL grants a local-only name. Empty dictionaries deny all repositories.
* `-bucket` enables the S3 provider. Pass a borrowed `-s3` client or set `-s3-options` for an owned pure-tcl-aws-s3 client. That dictionary accepts a region, credentials provider and an S3-compatible endpoint. Only the host controls those settings. Scope credentials to the chosen object prefix.
* The default key is `git/<scope>/<name>.gitpack`. Change `git` with `-prefix`. Use a trusted store. SHA-256 detects corruption. The object contains a versioned manifest, remote identity, tracked branch, depth, shallow boundaries, direct references and their reachable Git objects. Configuration, credentials, hooks, indexes and arbitrary files are excluded. Load validates policy and reconstructs and verifies a new repository before publishing it locally.
* Alternatively pass `-storage $commandPrefix`. The host implements `exists key` returning a boolean, `get key` returning bytes and `put key bytes` atomically replacing one object. Raise errors on failures. No S3 client is created.
* The defaults for `-max-repositories`, `-max-depth`, `-max-entries`, `-max-file-bytes`, `-max-repository-bytes` and `-timeout` are 10, 100, 10000, 1048576, 104857600 and 30 seconds. Limits apply to packed storage, entries, file and patch output and transfer progress. Set process socket limits at startup and a job deadline for blocking operations. The S3 client buffers one object. Use bounded, trusted storage and size the worker accordingly.
* Commands sharing a local scope take an exclusive lock. A busy scope returns `TTREK GIT BUSY`. Use one publisher at a time for each remote key. Saves replace the object. Coordinate independent workers in the host.

The example sends a dictionary with previous, current, full, upserts and withdrawals. Upserts map package/version paths to recipe JSON, referenced scripts and patch bytes. Script and patch changes trigger a refresh even when the JSON is unchanged. The path determines the catalog identity. A full batch enumerates every version. Incremental batches withdraw only explicitly removed versions. Apply batches idempotently and save after publication. If the upload fails, a fresh job can replay the previous batch.

## Tests

Run `make test` with the dependencies on TCLLIBPATH. Test fixtures use the Git CLI to construct local history. `make test-s3` uses Python 3 to run a loopback S3 fixture and two independent Tcl processes. `make test-live` also reads the public registry over Git HTTPS, restores a historical baseline, syncs the live branch, and verifies both recipe additions and a patch-only update. No live storage credentials are used.
