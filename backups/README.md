# Smart Business Pro — Backup & Recovery Runbook

## Scope and safety
This runbook is documentation only. It does not contain database exports, customer records, Storage objects, API keys, passwords, service-role keys, or other secrets.

Never commit database dumps, .env files, access tokens, customer documents, or private Storage files to this Git repository. Keep backups outside the application repository and encrypt them before off-device storage.

## Backup layers
1. Database: Export the production PostgreSQL database using the current Supabase CLI and the documented database dump workflow. Confirm the CLI version and command options with supabase --help and supabase db dump --help before running.
2. Storage: Back up Storage objects separately from the database. Preserve bucket names and object paths; do not make public copies of private/customer documents.
3. Application source: Git history is the source-code recovery layer. It is not a database or Storage backup.
4. Secrets/configuration: Maintain a separately encrypted inventory of required secret names and configuration steps. Never store secret values in Git or in this runbook.

## Safe backup procedure
1. Confirm the project reference and that the intended source is production.
2. Record the backup timestamp, project reference, CLI version, database version, and export status in a private backup log.
3. Export the database to a local, access-restricted folder outside this repository.
4. Export/download Storage objects separately using an authenticated, least-privilege method. Do not expose private files through public URLs.
5. Encrypt each backup before copying it to an independent storage destination.
6. Verify file sizes and SHA-256 checksums after upload.
7. Keep at least one independent copy separate from the production Supabase project and GitHub repository.
8. Apply a retention schedule only after confirming legal, operational, and customer-data requirements.

## Restore test procedure
1. Restore into a separate disposable test project/environment — never directly over production.
2. Restore the database first, then restore Storage objects while preserving paths.
3. Verify schema/migrations, table counts, key relationships, RLS policies, Storage policies, and required Edge Function configuration.
4. Run application smoke tests for sign-in, shop isolation, order flows, owner authorization, and payment verification using test accounts and test gateway mode.
5. Record the result, restore duration, missing items, and corrective actions.
6. Do not claim recovery readiness until a successful isolated restore has been demonstrated.

## Current project notes (31 Dec 2026)
- Supabase project reference: wqlopfftzvsjsxmrmxeq.
- Current database size observed during read-only inspection: approximately 20 MB.
- Public tables observed: 54; private tables observed: 6.
- Storage buckets previously observed: product-images and shop-logos.
- A prior inventory observed one object in product-images and zero objects in shop-logos; re-check before any actual export because Storage can change.
- Supabase Free plan does not provide scheduled automatic database backups. Confirm current plan capabilities in the Supabase dashboard before relying on any backup schedule.

## Status
- [x] Documented backup layers and safe handling rules.
- [ ] Create first encrypted database export outside GitHub.
- [ ] Create first separate Storage export.
- [ ] Copy encrypted backups to an independent destination.
- [ ] Verify checksums after transfer.
- [ ] Perform and document an isolated restore test.
- [ ] Establish and test a recurring schedule.

## Critical rule
No destructive restore, production overwrite, bucket-policy change, plan upgrade, or billing change is authorized by this document. Obtain explicit owner approval before any such action.
