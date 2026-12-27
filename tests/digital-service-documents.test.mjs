import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const migration = readFileSync(
  "supabase/migrations/20261227061000_add_digital_service_private_document_vault.sql",
  "utf8",
);
const workspace = readFileSync("shopkeeper.html", "utf8");
const publicRequest = readFileSync("digital-service-request.html", "utf8");

test("Digital Seva document bucket is private and tightly bounded", () => {
  assert.match(migration, /'digital-service-documents',[\s\S]*?false,[\s\S]*?10485760/);
  assert.match(migration, /array\['application\/pdf','image\/jpeg','image\/png'\]/);
  assert.match(migration, /public\.digital_service_documents[\s\S]*?enable row level security/i);
  assert.match(migration, /digital_service_documents_mime_extension_check/);
  assert.match(migration, /length\(btrim\(file_name\)\) between 1 and 180/);
});

test("document metadata writes require the active owning shopkeeper and matching case", () => {
  assert.match(migration, /uploaded_by = auth\.uid\(\)/);
  assert.match(migration, /consent_confirmed_by = auth\.uid\(\)/);
  assert.match(migration, /consent_confirmed_at timestamptz not null default now\(\)/);
  assert.match(migration, /private\.is_active_subscribed_shop\(shop_id\)/);
  assert.match(migration, /a\.shop_id = digital_service_documents\.shop_id/);
  assert.match(migration, /private\.is_digital_service_document_owner\(shop_id\)/);
  assert.match(migration, /grant select, insert on public\.digital_service_documents to authenticated/i);
  assert.doesNotMatch(migration, /grant[^;]*delete[^;]*digital_service_documents/i);
  assert.match(migration, /public\.delete_digital_service_document[\s\S]*?security invoker/i);
  assert.match(migration, /application_id uuid not null references public\.digital_service_applications\(id\) on delete restrict/);
});

test("owner helper enforces the authenticated shopkeeper's own active account", () => {
  const helper = migration.split("create or replace function private.is_digital_service_document_owner")[1]?.split("$function$;")[0] || "";
  assert.ok(helper.includes("s.owner_id = auth.uid()"));
  assert.ok(helper.includes("p.role = 'shopkeeper'::public.user_role"));
  assert.ok(helper.includes("p.is_active = true"));
  assert.ok(helper.includes("security definer"));
  assert.ok(helper.includes("set search_path = ''"));
});

test("Storage reads, uploads and deletes are bucket- and tenant-scoped", () => {
  assert.match(migration, /digital_service_documents_storage_read[\s\S]*?bucket_id = 'digital-service-documents'/);
  assert.match(migration, /digital_service_documents_storage_upload[\s\S]*?private\.is_active_subscribed_shop\(s\.id\)/);
  assert.match(migration, /d\.object_path = objects\.name[\s\S]*?d\.uploaded_by = auth\.uid\(\)/);
  assert.match(migration, /digital_service_documents_storage_delete[\s\S]*?private\.is_digital_service_document_owner\(s\.id\)/);
  assert.match(migration, /public = false/);
});

test("shopkeeper uploads validate size, MIME and file signature and use short-lived downloads", () => {
  assert.match(workspace, /file\.size>10485760/);
  assert.match(workspace, /application\/pdf","image\/jpeg","image\/png/);
  assert.match(workspace, /hasAllowedDigitalDocumentSignature/);
  assert.match(workspace, /consentBox\.checked/);
  assert.match(workspace, /consent_confirmed_by:currentUser\.id/);
  assert.match(workspace, /createSignedUrl\(doc\.object_path,60/);
  assert.match(workspace, /\.remove\(\[doc\.object_path\]\)/);
  assert.match(workspace, /db\.rpc\("delete_digital_service_document"/);
  assert.doesNotMatch(workspace, /from\("digital_service_documents"\)\.delete\(\)/);
});

test("public Digital Seva request form remains text-only", () => {
  assert.doesNotMatch(publicRequest, /type=["']file["']/i);
  assert.match(publicRequest, /Do not enter Aadhaar\/PAN numbers, passwords, OTPs/);
});

test("migration is a single clean idempotent definition with no appended fragments", () => {
  assert.equal((migration.match(/create table if not exists public\\.digital_service_documents/gi) || []).length, 1);
  assert.equal((migration.match(/create or replace function private\\.is_digital_service_document_owner/gi) || []).length, 1);
  assert.equal((migration.match(/create or replace function private\\.delete_digital_service_document/gi) || []).length, 1);
  assert.equal((migration.match(/create policy digital_service_documents_/gi) || []).length, 5);
  assert.doesNotMatch(migration, /^\\s*\\)\\s*or\\s*\\(/m);
  assert.match(migration, /comment on table public\\.digital_service_documents is[\\s\\S]*?;\\s*$/);
});
