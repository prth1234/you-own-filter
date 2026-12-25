begin;
create table if not exists public.messages (
  uid text primary key,
  id text not null unique check (id ~ '^[A-Z]{2}-[0-9]{3,}$'),
  kind text not null check (kind in ('image','link','note','pdf')),
  category text not null check (category in ('WK','LE','ID','TS','SH','TR','FD','PE','FN','HL','DC','ME','GN')),
  text text not null default '',
  url text,
  file_name text,
  object_path text,
  created_at timestamptz not null default now(),
  album text,
  source_order integer
);
create index if not exists messages_timeline on public.messages (created_at, source_order, uid);
-- Supports next_chat_id() prefix lookups (`WHERE id LIKE 'XX-%'`) without scanning the whole table.
create index if not exists messages_id_prefix on public.messages (id text_pattern_ops);
-- Composite index for category-filtered timeline queries.
create index if not exists messages_category_timeline on public.messages (category, created_at desc);
create table if not exists public.id_sequences (
  prefix text primary key,
  last_value integer not null
);
alter table public.messages enable row level security;
alter table public.id_sequences enable row level security;
revoke all on table public.messages, public.id_sequences from anon, authenticated;
grant all on table public.messages, public.id_sequences to service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('archive-media', 'archive-media', false, 52428800,
        array['image/jpeg','image/png','image/webp','image/gif','image/avif','application/pdf'])
on conflict (id) do nothing;

create or replace function public.next_chat_id(p_prefix text) returns text
language plpgsql set search_path = '' as $$
declare n integer;
begin
  insert into public.id_sequences (prefix,last_value)
  values (p_prefix, (select coalesce(max(split_part(id,'-',2)::integer),0)+1
                    from public.messages where id like p_prefix || '-%'))
  on conflict (prefix) do update set last_value =
    greatest(public.id_sequences.last_value+1, excluded.last_value)
  returning last_value into n;
  return p_prefix || '-' || lpad(n::text,greatest(3,length(n::text)),'0');
end;
$$;

create or replace function public.create_chat_messages(p_items jsonb)
returns setof public.messages language plpgsql set search_path = '' as $$
declare item jsonb; saved public.messages; media text;
begin
  perform pg_catalog.pg_advisory_xact_lock(583632018);
  for item in select value from pg_catalog.jsonb_array_elements(p_items) loop
    select * into saved from public.messages where uid = item->>'uid';
    if not found then
      media := item->>'object_path';
      if media is not null and not exists (
        select 1 from storage.objects where bucket_id = 'archive-media' and name = media
      ) then raise exception 'Photo upload is missing'; end if;
      insert into public.messages(uid,id,kind,category,text,url,file_name,object_path,album,created_at)
      values (item->>'uid', public.next_chat_id(case when item->>'kind' = 'note' and item->>'category' = 'GN' then 'NT' else item->>'category' end),
              item->>'kind',item->>'category',item->>'text',item->>'url',item->>'file_name',media,
              item->>'album',now() + (item->>'position')::integer * interval '1 millisecond')
      returning * into saved;
    end if;
    return next saved;
  end loop;
end;
$$;

create or replace function public.edit_chat_message(p_uid text,p_text text,p_category text)
returns setof public.messages language plpgsql set search_path = '' as $$
declare saved public.messages;
begin
  perform pg_catalog.pg_advisory_xact_lock(583632018);
  select * into saved from public.messages where uid=p_uid;
  if not found then return; end if;
  if saved.category <> p_category then
    insert into public.id_sequences(prefix,last_value)
    values (split_part(saved.id,'-',1), split_part(saved.id,'-',2)::integer)
    on conflict (prefix) do update set last_value =
      greatest(public.id_sequences.last_value, excluded.last_value);
  end if;
  update public.messages
  set text=p_text, category=p_category,
      id=case when saved.category=p_category then saved.id
              else public.next_chat_id(case when saved.kind='note' and p_category='GN' then 'NT' else p_category end) end
  where uid=p_uid returning * into saved;
  return next saved;
end;
$$;

revoke execute on function public.next_chat_id(text), public.create_chat_messages(jsonb), public.edit_chat_message(text,text,text) from public, anon, authenticated;
grant execute on function public.next_chat_id(text), public.create_chat_messages(jsonb), public.edit_chat_message(text,text,text) to service_role;
commit;
