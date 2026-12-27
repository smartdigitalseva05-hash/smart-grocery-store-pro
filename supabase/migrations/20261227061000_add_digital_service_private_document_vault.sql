-- Private, shop-scoped document attachments for Digital Seva applications.
-- The public customer request form remains text-only. Uploads are performed by the
-- authenticated shopkeeper after obtaining the applicant's informed consent.

create or replace function private.is_digital_service_document_owner(p_shop_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.shops s
    join public.profiles p on p.id = s.owner_id
    where s.id = p_shop_id
      and s.owner_id = auth.uid()
      and p.role = 'shopkeeper'::public.user_role
      and p.is_active = true
  );
$function$;

revoke all on function private.is_digital_service_document_owner(uuid) from public, anon;
grant execute on function private.is_digital_service_document_owner(uuid) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'digital-service-documents',
  'digital-service-documents',
  false,
  10485760,
  array['application/pdf','image/jpeg','image/png']::text[]
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

create table if not exists public.digital_service_documents (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete restrict,
  application_id uuid not null references public.digital_service_applications(id) on delete restrict,
  uploaded_by uuid not null references auth.users(id) on delete restrict,
  consent_confirmed_by uuid not null references auth.users(id) on delete restrict,
  consent_confirmed_at timestamptz not null default now(),
  object_path text not null unique,
  file_name text not null,
  mime_type text not null check (mime_type in ('application/pdf','image/jpeg','image/png')),
  file_size bigint not null check (file_size between 1 and 10485760),
  created_at timestamptz not null default now(),
  constraint digital_service_documents_path_scope_check check (
    split_part(object_path, '/', 1) = shop_id::text
    and split_part(object_path, '/', 2) = application_id::text
    and array_length(string_to_array(object_path, '/'), 1) = 3
    and split_part(object_path, '/', 3) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|jpg|jpeg|png)$'
  ),
  constraint digital_service_documents_mime_extension_check check (
    (mime_type = 'application/pdf' and lower(object_path) like '%.pdf')
    or (mime_type = 'image/jpeg' and (lower(object_path) like '%.jpg' or lower(object_path) like '%.jpeg'))
    or (mime_type = 'image/png' and lower(object_path) like '%.png')
  ),
  constraint digital_service_documents_file_name_check check (
    length(btrim(file_name)) between 1 and 180
    and position('/' in file_name) = 0
    and position(chr(92) in file_name) = 0
  )
);

create index if not exists digital_service_documents_application_created_idx
  on public.digital_service_documents (shop_id, application_id, created_at desc);

alter table public.digital_service_documents enable row level security;

revoke all on public.digital_service_documents from anon, public;
grant select, insert on public.digital_service_documents to authenticated;

drop policy if exists digital_service_documents_owner_read on public.digital_service_documents;
create policy digital_service_documents_owner_read
on public.digital_service_documents
for select to authenticated
using (private.is_digital_service_document_owner(shop_id));

drop policy if exists digital_service_documents_owner_upload on public.digital_service_documents;
create policy digital_service_documents_owner_upload
on public.digital_service_documents
for insert to authenticated
with check (
  uploaded_by = auth.uid()
  and consent_confirmed_by = auth.uid()
  and private.is_active_subscribed_shop(shop_id)
  and exists (
    select 1
    from public.digital_service_applications a
    where a.id = application_id
      and a.shop_id = digital_service_documents.shop_id
  )
);

create or replace function private.delete_digital_service_document(p_document_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_shop_id uuid;
  v_object_path text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select d.shop_id, d.object_path
    into v_shop_id, v_object_path
  from public.digital_service_documents d
  where d.id = p_document_id;

  if not found then
    return;
  end if;

  if not private.is_digital_service_document_owner(v_shop_id) then
    raise exception 'Not authorized to delete this document' using errcode = '42501';
  end if;

  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'digital-service-documents'
      and o.name = v_object_path
  ) then
    raise exception 'Delete the stored file before deleting its metadata' using errcode = '55000';
  end if;

  delete from public.digital_service_documents d
  where d.id = p_document_id
    and d.shop_id = v_shop_id;
end;
$function$;

revoke all on function private.delete_digital_service_document(uuid) from public, anon;
grant execute on function private.delete_digital_service_document(uuid) to authenticated;

create or replace function public.delete_digital_service_document(p_document_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.delete_digital_service_document(p_document_id);
$function$;

revoke all on function public.delete_digital_service_document(uuid) from public, anon;
grant execute on function public.delete_digital_service_document(uuid) to authenticated;

drop policy if exists digital_service_documents_storage_read on storage.objects;
create policy digital_service_documents_storage_read
on storage.objects
for select to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    join public.digital_service_documents d
      on d.application_id = a.id
     and d.shop_id = s.id
     and d.object_path = objects.name
    where s.id::text = (storage.foldername(objects.name))[1]
      and a.id::text = (storage.foldername(objects.name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

drop policy if exists digital_service_documents_storage_upload on storage.objects;
create policy digital_service_documents_storage_upload
on storage.objects
for insert to authenticated
with check (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    join public.digital_service_documents d
      on d.shop_id = s.id
     and d.application_id = a.id
     and d.object_path = objects.name
     and d.uploaded_by = auth.uid()
    where s.id::text = (storage.foldername(objects.name))[1]
      and a.id::text = (storage.foldername(objects.name))[2]
      and private.is_active_subscribed_shop(s.id)
  )
);

drop policy if exists digital_service_documents_storage_delete on storage.objects;
create policy digital_service_documents_storage_delete
on storage.objects
for delete to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

comment on table public.digital_service_documents is
  'Private, shop-scoped attachments for Digital Seva applications. Keep only necessary documents with applicant consent and delete them when no longer required.';
)
    or (mime_type = 'image/jpeg' and object_path ~* '\\.(jpg|jpeg)
);

create index if not exists digital_service_documents_application_created_idx
  on public.digital_service_documents (shop_id, application_id, created_at desc);

alter table public.digital_service_documents enable row level security;

revoke all on public.digital_service_documents from anon, public;
grant select, insert on public.digital_service_documents to authenticated;

drop policy if exists digital_service_documents_owner_read on public.digital_service_documents;
create policy digital_service_documents_owner_read
on public.digital_service_documents
for select to authenticated
using (private.is_digital_service_document_owner(shop_id));

drop policy if exists digital_service_documents_owner_upload on public.digital_service_documents;
create policy digital_service_documents_owner_upload
on public.digital_service_documents
for insert to authenticated
with check (
  uploaded_by = auth.uid()
  and private.is_active_subscribed_shop(shop_id)
  and exists (
    select 1
    from public.digital_service_applications a
    where a.id = application_id
      and a.shop_id = digital_service_documents.shop_id
  )
);

create or replace function private.delete_digital_service_document(p_document_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_shop_id uuid;
  v_object_path text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select d.shop_id, d.object_path
    into v_shop_id, v_object_path
  from public.digital_service_documents d
  where d.id = p_document_id;

  if not found then
    return;
  end if;

  if not private.is_digital_service_document_owner(v_shop_id) then
    raise exception 'Not authorized to delete this document' using errcode = '42501';
  end if;

  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'digital-service-documents'
      and o.name = v_object_path
  ) then
    raise exception 'Delete the stored file before deleting its metadata' using errcode = '55000';
  end if;

  delete from public.digital_service_documents d
  where d.id = p_document_id
    and d.shop_id = v_shop_id;
end;
$function$;

revoke all on function private.delete_digital_service_document(uuid) from public, anon;
grant execute on function private.delete_digital_service_document(uuid) to authenticated;

create or replace function public.delete_digital_service_document(p_document_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.delete_digital_service_document(p_document_id);
$function$;

revoke all on function public.delete_digital_service_document(uuid) from public, anon;
grant execute on function public.delete_digital_service_document(uuid) to authenticated;

drop policy if exists digital_service_documents_storage_read on storage.objects;
create policy digital_service_documents_storage_read
on storage.objects
for select to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    join public.digital_service_documents d
      on d.application_id = a.id
     and d.shop_id = s.id
     and d.object_path = objects.name
    where s.id::text = (storage.foldername(objects.name))[1]
      and a.id::text = (storage.foldername(objects.name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

drop policy if exists digital_service_documents_storage_upload on storage.objects;
create policy digital_service_documents_storage_upload
on storage.objects
for insert to authenticated
with check (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_active_subscribed_shop(s.id)
  )
);

drop policy if exists digital_service_documents_storage_delete on storage.objects;
create policy digital_service_documents_storage_delete
on storage.objects
for delete to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

comment on table public.digital_service_documents is
  'Private, shop-scoped attachments for Digital Seva applications. Keep only necessary documents with applicant consent and delete them when no longer required.';
)
    or (mime_type = 'image/png' and object_path ~* '\\.png
);

create index if not exists digital_service_documents_application_created_idx
  on public.digital_service_documents (shop_id, application_id, created_at desc);

alter table public.digital_service_documents enable row level security;

revoke all on public.digital_service_documents from anon, public;
grant select, insert on public.digital_service_documents to authenticated;

drop policy if exists digital_service_documents_owner_read on public.digital_service_documents;
create policy digital_service_documents_owner_read
on public.digital_service_documents
for select to authenticated
using (private.is_digital_service_document_owner(shop_id));

drop policy if exists digital_service_documents_owner_upload on public.digital_service_documents;
create policy digital_service_documents_owner_upload
on public.digital_service_documents
for insert to authenticated
with check (
  uploaded_by = auth.uid()
  and private.is_active_subscribed_shop(shop_id)
  and exists (
    select 1
    from public.digital_service_applications a
    where a.id = application_id
      and a.shop_id = digital_service_documents.shop_id
  )
);

create or replace function private.delete_digital_service_document(p_document_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_shop_id uuid;
  v_object_path text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select d.shop_id, d.object_path
    into v_shop_id, v_object_path
  from public.digital_service_documents d
  where d.id = p_document_id;

  if not found then
    return;
  end if;

  if not private.is_digital_service_document_owner(v_shop_id) then
    raise exception 'Not authorized to delete this document' using errcode = '42501';
  end if;

  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'digital-service-documents'
      and o.name = v_object_path
  ) then
    raise exception 'Delete the stored file before deleting its metadata' using errcode = '55000';
  end if;

  delete from public.digital_service_documents d
  where d.id = p_document_id
    and d.shop_id = v_shop_id;
end;
$function$;

revoke all on function private.delete_digital_service_document(uuid) from public, anon;
grant execute on function private.delete_digital_service_document(uuid) to authenticated;

create or replace function public.delete_digital_service_document(p_document_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.delete_digital_service_document(p_document_id);
$function$;

revoke all on function public.delete_digital_service_document(uuid) from public, anon;
grant execute on function public.delete_digital_service_document(uuid) to authenticated;

drop policy if exists digital_service_documents_storage_read on storage.objects;
create policy digital_service_documents_storage_read
on storage.objects
for select to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    join public.digital_service_documents d
      on d.application_id = a.id
     and d.shop_id = s.id
     and d.object_path = objects.name
    where s.id::text = (storage.foldername(objects.name))[1]
      and a.id::text = (storage.foldername(objects.name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

drop policy if exists digital_service_documents_storage_upload on storage.objects;
create policy digital_service_documents_storage_upload
on storage.objects
for insert to authenticated
with check (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_active_subscribed_shop(s.id)
  )
);

drop policy if exists digital_service_documents_storage_delete on storage.objects;
create policy digital_service_documents_storage_delete
on storage.objects
for delete to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

comment on table public.digital_service_documents is
  'Private, shop-scoped attachments for Digital Seva applications. Keep only necessary documents with applicant consent and delete them when no longer required.';
)
  ),
  constraint digital_service_documents_file_name_check check (
    length(btrim(file_name)) between 1 and 180
    and position('/' in file_name) = 0
    and position(chr(92) in file_name) = 0
  )
);

create index if not exists digital_service_documents_application_created_idx
  on public.digital_service_documents (shop_id, application_id, created_at desc);

alter table public.digital_service_documents enable row level security;

revoke all on public.digital_service_documents from anon, public;
grant select, insert on public.digital_service_documents to authenticated;

drop policy if exists digital_service_documents_owner_read on public.digital_service_documents;
create policy digital_service_documents_owner_read
on public.digital_service_documents
for select to authenticated
using (private.is_digital_service_document_owner(shop_id));

drop policy if exists digital_service_documents_owner_upload on public.digital_service_documents;
create policy digital_service_documents_owner_upload
on public.digital_service_documents
for insert to authenticated
with check (
  uploaded_by = auth.uid()
  and private.is_active_subscribed_shop(shop_id)
  and exists (
    select 1
    from public.digital_service_applications a
    where a.id = application_id
      and a.shop_id = digital_service_documents.shop_id
  )
);

create or replace function private.delete_digital_service_document(p_document_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_shop_id uuid;
  v_object_path text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select d.shop_id, d.object_path
    into v_shop_id, v_object_path
  from public.digital_service_documents d
  where d.id = p_document_id;

  if not found then
    return;
  end if;

  if not private.is_digital_service_document_owner(v_shop_id) then
    raise exception 'Not authorized to delete this document' using errcode = '42501';
  end if;

  if exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'digital-service-documents'
      and o.name = v_object_path
  ) then
    raise exception 'Delete the stored file before deleting its metadata' using errcode = '55000';
  end if;

  delete from public.digital_service_documents d
  where d.id = p_document_id
    and d.shop_id = v_shop_id;
end;
$function$;

revoke all on function private.delete_digital_service_document(uuid) from public, anon;
grant execute on function private.delete_digital_service_document(uuid) to authenticated;

create or replace function public.delete_digital_service_document(p_document_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.delete_digital_service_document(p_document_id);
$function$;

revoke all on function public.delete_digital_service_document(uuid) from public, anon;
grant execute on function public.delete_digital_service_document(uuid) to authenticated;

drop policy if exists digital_service_documents_storage_read on storage.objects;
create policy digital_service_documents_storage_read
on storage.objects
for select to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    join public.digital_service_documents d
      on d.application_id = a.id
     and d.shop_id = s.id
     and d.object_path = objects.name
    where s.id::text = (storage.foldername(objects.name))[1]
      and a.id::text = (storage.foldername(objects.name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

drop policy if exists digital_service_documents_storage_upload on storage.objects;
create policy digital_service_documents_storage_upload
on storage.objects
for insert to authenticated
with check (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_active_subscribed_shop(s.id)
  )
);

drop policy if exists digital_service_documents_storage_delete on storage.objects;
create policy digital_service_documents_storage_delete
on storage.objects
for delete to authenticated
using (
  bucket_id = 'digital-service-documents'
  and coalesce((storage.foldername(name))[1], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and coalesce((storage.foldername(name))[2], '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  and exists (
    select 1
    from public.digital_service_applications a
    join public.shops s on s.id = a.shop_id
    where s.id::text = (storage.foldername(name))[1]
      and a.id::text = (storage.foldername(name))[2]
      and private.is_digital_service_document_owner(s.id)
  )
);

comment on table public.digital_service_documents is
  'Private, shop-scoped attachments for Digital Seva applications. Keep only necessary documents with applicant consent and delete them when no longer required.';
