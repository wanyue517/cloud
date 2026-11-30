# Cloudlane production rollback

Production branch: `fix/mobile-app-polish`. The default branch is intentionally unchanged.

## Trigger without changing the default branch

GitHub normally requires a workflow_dispatch workflow on the default branch to show the Run workflow button. Until that changes, edit `.github/rollback-request.json` on the production branch and commit the edit. Only changes to this request file trigger the rollback workflow. Its initial action is disabled, so installation does not restore any production files.

To list available snapshots, set action to list, module to web/admin/mobile/backend/all, version to latest, requestId to a unique value, confirm to an empty string, and allowBackend to false. See the Actions log.

To restore a snapshot, set action to rollback, choose module and version (latest/second/third), choose a new unique requestId, set confirm to ROLLBACK, and set allowBackend to true only when explicitly acknowledging a backend or all-module restore. A started request cannot execute twice; change requestId for each new request. Prefer listing before restoring, and avoid running other production deployments concurrently.

When selecting all, the workflow requires a single complete snapshot containing all four modules. It does not assemble unrelated versions.

## Safety

Deployment and rollback share the cloudlane-production Actions concurrency group and server flock. Before rollback, affected modules are backed up; failure attempts recovery and health checks. Backend restore requires a stored Flyway migration fingerprint that matches the current database, plus explicit acknowledgement. This detects changes in Flyway history, not every possible application-level data incompatibility. The database dump is never automatically restored. Legacy snapshots without fingerprints cannot restore backend automatically.

Each successful snapshot records previous.versions, which identifies the content being backed up rather than the incoming deployment. Unknown legacy versions are removed from the current version manifest after rollback, forcing rebuild next time. The next deployable code push will compare against the restored versions and may publish newer code again; rollback does not rewrite Git history.

Keep three successful snapshots independently for Web, Admin, Mobile, Backend, and database. Failed snapshots are preserved; check free disk manually when failures accumulate. Full release rollback is only possible while a complete snapshot survives retention.

This workflow does not update an installed native iOS application, only the server-side Mobile/PWA.

Do not send deployment keys in chat or commit them to source control.
