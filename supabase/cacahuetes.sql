-- =====================================================================
--  CACAHUÈTES (Secret Santa) — tables + fonctions sécurisées
--  À coller dans : Supabase > SQL Editor > New query > Run
--  Peut être relancé sans risque (ne supprime aucune donnée).
--
--  Sécurité :
--   • Personne ne lit les tables directement (RLS sans règle = accès fermé).
--   • Le site passe uniquement par les fonctions cac_* ci-dessous.
--   • Mots de passe chiffrés (bcrypt) : personne ne peut les lire, même l'admin.
--   • Le tirage reste sur le serveur : chacun ne reçoit que SON résultat.
--   • 5 mauvais mots de passe = blocage 15 minutes.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- TABLES ----------
create table if not exists public.cac_groups (
  code          text primary key,
  name          text not null,
  admin_hash    text not null,
  admin_fails   int  not null default 0,
  admin_locked  timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.cac_people (
  id            uuid primary key default gen_random_uuid(),
  code          text not null references public.cac_groups(code) on delete cascade,
  name          text not null,
  pass_hash     text,                -- null = mot de passe pas encore créé
  fails         int  not null default 0,
  locked_until  timestamptz,
  created_at    timestamptz not null default now()
);
create unique index if not exists cac_people_name_idx on public.cac_people(code, lower(name));

create table if not exists public.cac_couples (
  code  text not null references public.cac_groups(code) on delete cascade,
  a     uuid not null references public.cac_people(id) on delete cascade,
  b     uuid not null references public.cac_people(id) on delete cascade,
  primary key (code, a, b)
);

create table if not exists public.cac_pairs (
  code      text not null references public.cac_groups(code) on delete cascade,
  giver     uuid not null references public.cac_people(id) on delete cascade,
  receiver  uuid not null references public.cac_people(id) on delete cascade,
  primary key (code, giver)
);

create table if not exists public.cac_messages (
  id          bigserial primary key,
  code        text not null references public.cac_groups(code) on delete cascade,
  giver       uuid not null,
  receiver    uuid not null,
  from_role   text not null check (from_role in ('giver','receiver')),
  body        text not null,
  created_at  timestamptz not null default now()
);
create index if not exists cac_messages_thread_idx on public.cac_messages(code, giver, receiver, created_at);

alter table public.cac_groups   enable row level security;
alter table public.cac_people   enable row level security;
alter table public.cac_couples  enable row level security;
alter table public.cac_pairs    enable row level security;
alter table public.cac_messages enable row level security;
-- (aucune règle = aucune lecture/écriture directe possible)

-- (anciennes versions éventuelles, recréées plus bas)
drop function if exists public.cac_auth(text,text,text);
drop function if exists public.cac_admin_auth(text,text);
drop function if exists public.cac_messages(text,text,text,text);
drop function if exists public.cac_send(text,text,text,text,text);
drop function if exists public.cac_admin_update(text,text,text,text[],jsonb);
drop function if exists public.cac_admin_reset(text,text,text);

-- ---------- OUTILS INTERNES ----------
create or replace function public.cac_norm(t text) returns text language sql immutable as $$
  select lower(trim(regexp_replace(coalesce(t,''), '\s+', ' ', 'g')));
$$;

-- Tirage côté serveur : un seul grand cercle, sans couple ensemble
create or replace function public.cac_draw(p_code text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
declare ids uuid[]; n int; ok boolean; i int; try int;
begin
  delete from cac_pairs where code = p_code;
  select array_agg(id) into ids from cac_people where code = p_code;
  n := coalesce(array_length(ids,1),0);
  if n < 3 then return false; end if;
  for try in 1..3000 loop
    select array_agg(x order by random()) into ids from unnest(ids) x;
    ok := true;
    for i in 1..n loop
      if exists (select 1 from cac_couples c where c.code = p_code and
                 ((c.a = ids[i] and c.b = ids[(i % n) + 1]) or (c.b = ids[i] and c.a = ids[(i % n) + 1]))) then
        ok := false; exit;
      end if;
    end loop;
    if ok then
      for i in 1..n loop
        insert into cac_pairs(code, giver, receiver) values (p_code, ids[i], ids[(i % n) + 1]);
      end loop;
      return true;
    end if;
  end loop;
  return false;
end $$;

-- Vérifie prénom + mot de passe. Renvoie l'id, ou 'ERR:raison'.
-- (Pas d'exception ici : sinon le compteur d'essais ratés serait annulé.)
create or replace function public.cac_auth(p_code text, p_name text, p_pass text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare p cac_people;
begin
  select * into p from cac_people where code = upper(p_code) and lower(name) = cac_norm(p_name);
  if not found then return 'ERR:personne_inconnue'; end if;
  if p.pass_hash is null then return 'ERR:pas_de_mot_de_passe'; end if;
  if p.locked_until is not null and p.locked_until > now() then return 'ERR:bloque'; end if;
  if crypt(coalesce(p_pass,''), p.pass_hash) <> p.pass_hash then
    update cac_people set
      locked_until = case when fails + 1 >= 5 then now() + interval '15 minutes' else locked_until end,
      fails        = case when fails + 1 >= 5 then 0 else fails + 1 end
    where id = p.id;
    return 'ERR:mauvais_mot_de_passe';
  end if;
  if p.fails > 0 or p.locked_until is not null then update cac_people set fails = 0, locked_until = null where id = p.id; end if;
  return p.id::text;
end $$;

create or replace function public.cac_admin_auth(p_code text, p_pass text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare g cac_groups;
begin
  select * into g from cac_groups where code = upper(p_code);
  if not found then return 'ERR:code_inconnu'; end if;
  if g.admin_locked is not null and g.admin_locked > now() then return 'ERR:bloque'; end if;
  if crypt(coalesce(p_pass,''), g.admin_hash) <> g.admin_hash then
    update cac_groups set
      admin_locked = case when admin_fails + 1 >= 5 then now() + interval '15 minutes' else admin_locked end,
      admin_fails  = case when admin_fails + 1 >= 5 then 0 else admin_fails + 1 end
    where code = g.code;
    return 'ERR:mauvais_mot_de_passe';
  end if;
  if g.admin_fails > 0 or g.admin_locked is not null then update cac_groups set admin_fails = 0, admin_locked = null where code = g.code; end if;
  return 'OK';
end $$;

-- Enregistre la liste des prénoms + couples (création ou modification), puis refait le tirage
create or replace function public.cac_apply_people(p_code text, p_people text[], p_couples jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare nm text; c jsonb; ida uuid; idb uuid; clean text[];
begin
  select array_agg(distinct left(trim(x),30)) into clean from unnest(p_people) x where trim(x) <> '';
  if coalesce(array_length(clean,1),0) < 3 then raise exception 'au_moins_3'; end if;
  if array_length(clean,1) > 60 then raise exception 'trop_de_personnes'; end if;
  -- retire ceux qui ne sont plus dans la liste (garde le mot de passe des autres)
  delete from cac_people where code = p_code and lower(name) not in (select cac_norm(x) from unnest(clean) x);
  foreach nm in array clean loop
    if not exists (select 1 from cac_people where code = p_code and lower(name) = cac_norm(nm)) then
      insert into cac_people(code, name) values (p_code, nm);
    end if;
  end loop;
  delete from cac_couples where code = p_code;
  for c in select * from jsonb_array_elements(coalesce(p_couples,'[]'::jsonb)) loop
    select id into ida from cac_people where code = p_code and lower(name) = cac_norm(c->>0);
    select id into idb from cac_people where code = p_code and lower(name) = cac_norm(c->>1);
    if ida is not null and idb is not null and ida <> idb then
      insert into cac_couples(code, a, b) values (p_code, ida, idb) on conflict do nothing;
    end if;
  end loop;
  delete from cac_messages where code = p_code;   -- nouveau tirage = nouvelles discussions
  if not cac_draw(p_code) then raise exception 'tirage_impossible'; end if;
  update cac_groups set updated_at = now() where code = p_code;
end $$;

-- ---------- FONCTIONS APPELÉES PAR LE SITE ----------

-- Créer une cacahuète → renvoie le code à partager
create or replace function public.cac_create(p_name text, p_admin_pass text, p_people text[], p_couples jsonb)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare v_code text; alphabet text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; i int;
begin
  if length(coalesce(p_admin_pass,'')) < 6 then raise exception 'mot_de_passe_trop_court'; end if;
  loop
    v_code := '';
    for i in 1..6 loop v_code := v_code || substr(alphabet, 1 + floor(random()*length(alphabet))::int, 1); end loop;
    exit when not exists (select 1 from cac_groups where code = v_code);
  end loop;
  insert into cac_groups(code, name, admin_hash)
  values (v_code, coalesce(nullif(left(trim(p_name),40),''),'Cacahuètes'), crypt(p_admin_pass, gen_salt('bf')));
  perform cac_apply_people(v_code, p_people, p_couples);
  return v_code;
end $$;

-- Infos publiques d'une cacahuète (nom + prénoms), SANS le tirage
create or replace function public.cac_group(p_code text) returns jsonb
language sql security definer set search_path = public, extensions as $$
  select jsonb_build_object('code', g.code, 'name', g.name,
    'people', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'has_pass', p.pass_hash is not null) order by p.name)
                        from cac_people p where p.code = g.code), '[]'::jsonb))
  from cac_groups g where g.code = upper(p_code);
$$;

-- Première visite : créer son mot de passe (6 caractères minimum)
create or replace function public.cac_set_password(p_code text, p_name text, p_pass text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare p cac_people;
begin
  if length(coalesce(p_pass,'')) < 6 then raise exception 'mot_de_passe_trop_court'; end if;
  select * into p from cac_people where code = upper(p_code) and lower(name) = cac_norm(p_name);
  if not found then raise exception 'personne_inconnue'; end if;
  if p.pass_hash is not null then raise exception 'mot_de_passe_deja_cree'; end if;
  update cac_people set pass_hash = crypt(p_pass, gen_salt('bf')), fails = 0, locked_until = null where id = p.id;
end $$;

-- Mon résultat : à qui j'offre → {me, gives_to, group} ou {error}
create or replace function public.cac_me(p_code text, p_name text, p_pass text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text; me uuid;
begin
  a := cac_auth(p_code, p_name, p_pass);
  if a like 'ERR:%' then return jsonb_build_object('error', substr(a,5)); end if;
  me := a::uuid;
  return jsonb_build_object('me', (select name from cac_people where id = me),
                            'gives_to', (select p.name from cac_pairs x join cac_people p on p.id = x.receiver where x.giver = me),
                            'group', (select name from cac_groups where code = upper(p_code)));
end $$;

-- Lire une discussion : 'give' = avec la personne à qui j'offre ; 'get' = avec mon père Noël secret
-- → {messages:[{mine, body, at}]} ou {error}
create or replace function public.cac_messages(p_code text, p_name text, p_pass text, p_thread text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text; me uuid; g uuid; r uuid; my_role text;
begin
  a := cac_auth(p_code, p_name, p_pass);
  if a like 'ERR:%' then return jsonb_build_object('error', substr(a,5)); end if;
  me := a::uuid;
  if p_thread = 'give' then select giver, receiver into g, r from cac_pairs where code = upper(p_code) and giver = me; my_role := 'giver';
  else select giver, receiver into g, r from cac_pairs where code = upper(p_code) and receiver = me; my_role := 'receiver'; end if;
  if g is null then return jsonb_build_object('messages', '[]'::jsonb); end if;
  return jsonb_build_object('messages', coalesce((select jsonb_agg(jsonb_build_object('mine', m.from_role = my_role, 'body', m.body, 'at', m.created_at) order by m.created_at)
    from (select * from cac_messages where code = upper(p_code) and giver = g and receiver = r order by created_at desc limit 300) m), '[]'::jsonb));
end $$;

-- Envoyer un message → {ok:true} ou {error}
create or replace function public.cac_send(p_code text, p_name text, p_pass text, p_thread text, p_body text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text; me uuid; g uuid; r uuid; my_role text;
begin
  a := cac_auth(p_code, p_name, p_pass);
  if a like 'ERR:%' then return jsonb_build_object('error', substr(a,5)); end if;
  me := a::uuid;
  if coalesce(length(trim(p_body)),0) = 0 then return jsonb_build_object('ok', true); end if;
  if p_thread = 'give' then select giver, receiver into g, r from cac_pairs where code = upper(p_code) and giver = me; my_role := 'giver';
  else select giver, receiver into g, r from cac_pairs where code = upper(p_code) and receiver = me; my_role := 'receiver'; end if;
  if g is null then return jsonb_build_object('error', 'pas_de_tirage'); end if;
  if (select count(*) from cac_messages where code = upper(p_code) and giver = g and receiver = r and from_role = my_role
      and created_at > now() - interval '1 minute') >= 20 then
    return jsonb_build_object('error', 'trop_de_messages');
  end if;
  insert into cac_messages(code, giver, receiver, from_role, body) values (upper(p_code), g, r, my_role, left(trim(p_body), 500));
  return jsonb_build_object('ok', true);
end $$;

-- ---------- ORGANISATEUR ----------
create or replace function public.cac_admin_get(p_code text, p_admin_pass text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text;
begin
  a := cac_admin_auth(p_code, p_admin_pass);
  if a <> 'OK' then return jsonb_build_object('error', substr(a,5)); end if;
  return (select jsonb_build_object('code', g.code, 'name', g.name,
    'people', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'has_pass', p.pass_hash is not null) order by p.name) from cac_people p where p.code = g.code), '[]'::jsonb),
    'couples', coalesce((select jsonb_agg(jsonb_build_array(pa.name, pb.name)) from cac_couples c join cac_people pa on pa.id = c.a join cac_people pb on pb.id = c.b where c.code = g.code), '[]'::jsonb))
    from cac_groups g where g.code = upper(p_code));
end $$;

-- Modifier la liste → refait le tirage. {ok:true} ou {error}
create or replace function public.cac_admin_update(p_code text, p_admin_pass text, p_name text, p_people text[], p_couples jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text;
begin
  a := cac_admin_auth(p_code, p_admin_pass);
  if a <> 'OK' then return jsonb_build_object('error', substr(a,5)); end if;
  update cac_groups set name = coalesce(nullif(left(trim(p_name),40),''), name) where code = upper(p_code);
  perform cac_apply_people(upper(p_code), p_people, p_couples);
  return jsonb_build_object('ok', true);
end $$;

-- Mot de passe oublié : l'organisateur le réinitialise, la personne en recrée un
create or replace function public.cac_admin_reset(p_code text, p_admin_pass text, p_person text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a text;
begin
  a := cac_admin_auth(p_code, p_admin_pass);
  if a <> 'OK' then return jsonb_build_object('error', substr(a,5)); end if;
  update cac_people set pass_hash = null, fails = 0, locked_until = null where code = upper(p_code) and lower(name) = cac_norm(p_person);
  if not found then return jsonb_build_object('error', 'personne_inconnue'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- Pour TA page admin du site (aucun tirage ni message lisible, juste des chiffres)
create or replace function public.cac_stats() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'réservé à l''admin'; end if;
  return jsonb_build_object(
    'groups',   (select count(*) from cac_groups),
    'people',   (select count(*) from cac_people),
    'active',   (select count(*) from cac_people where pass_hash is not null),
    'messages', (select count(*) from cac_messages),
    'list',     coalesce((select jsonb_agg(jsonb_build_object('name', g.name, 'created_at', g.created_at,
                   'people', (select count(*) from cac_people p where p.code = g.code),
                   'active', (select count(*) from cac_people p where p.code = g.code and p.pass_hash is not null),
                   'messages', (select count(*) from cac_messages m where m.code = g.code)) order by g.created_at desc)
                 from cac_groups g), '[]'::jsonb));
end $$;

-- ---------- DROITS ----------
revoke all on function public.cac_draw(text), public.cac_auth(text,text,text), public.cac_admin_auth(text,text),
  public.cac_apply_people(text,text[],jsonb) from public, anon, authenticated;
grant execute on function public.cac_create(text,text,text[],jsonb)               to anon, authenticated;
grant execute on function public.cac_group(text)                                   to anon, authenticated;
grant execute on function public.cac_set_password(text,text,text)                  to anon, authenticated;
grant execute on function public.cac_me(text,text,text)                            to anon, authenticated;
grant execute on function public.cac_messages(text,text,text,text)                 to anon, authenticated;
grant execute on function public.cac_send(text,text,text,text,text)                to anon, authenticated;
grant execute on function public.cac_admin_get(text,text)                          to anon, authenticated;
grant execute on function public.cac_admin_update(text,text,text,text[],jsonb)     to anon, authenticated;
grant execute on function public.cac_admin_reset(text,text,text)                   to anon, authenticated;
grant execute on function public.cac_stats()                                       to authenticated;
