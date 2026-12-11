-- types

create type user_role       as enum ('recipient', 'admin', 'driver');
create type account_status  as enum ('pending', 'active');
create type category_status as enum ('high', 'low', 'out');
create type request_status  as enum ('pending', 'ready', 'routed', 'out_for_delivery', 'delivered');
create type route_status    as enum ('draft', 'assigned', 'in_progress', 'completed');

-- d1 accounts

create table users (
  id                  serial primary key,
  email               text not null,
  password_hash       text not null,
  role                user_role not null,
  status              account_status not null default 'pending',
  full_name           text not null,
  phone               text,
  failed_login_count  integer not null default 0 check (failed_login_count >= 0),
  locked_until        timestamptz,
  approved_by         integer references users (id),
  approved_at         timestamptz,
  created_at          timestamptz not null default now()
);

create unique index users_email_unique on users (lower(email));

create table sessions (
  id          text primary key,
  user_id     integer not null references users (id) on delete cascade,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null
);

create index sessions_user_idx on sessions (user_id);

create table password_reset_tokens (
  id          serial primary key,
  user_id     integer not null references users (id) on delete cascade,
  token_hash  text not null unique,
  expires_at  timestamptz not null,
  used_at     timestamptz,
  created_at  timestamptz not null default now()
);

-- d2 profiles

create table recipient_profiles (
  user_id               integer primary key references users (id) on delete cascade,
  address_line1         text not null,
  address_line2         text,
  city                  text not null,
  state                 text not null check (length(state) = 2),
  zip                   text not null check (zip ~ '^[0-9]{5}$'),
  latitude              numeric(9, 6) not null,
  longitude             numeric(9, 6) not null,
  household_size        integer not null check (household_size > 0),
  is_veteran            boolean not null default false,
  has_infant            boolean not null default false,
  has_pets              boolean not null default false,
  dietary_restrictions  text,
  updated_at            timestamptz not null default now()
);

-- d3 inventory status

create table food_categories (
  id          serial primary key,
  name        text not null unique,
  status      category_status not null default 'high',
  updated_by  integer references users (id),
  updated_at  timestamptz not null default now()
);

create table package_presets (
  id           serial primary key,
  name         text not null unique,
  description  text,
  is_active    boolean not null default true
);

-- d4 requests

create table requests (
  id                    serial primary key,
  recipient_id          integer not null references users (id),
  preset_id             integer not null references package_presets (id),
  status                request_status not null default 'pending',

  address_line1         text not null,
  address_line2         text,
  city                  text not null,
  state                 text not null,
  zip                   text not null,
  latitude              numeric(9, 6) not null,
  longitude             numeric(9, 6) not null,
  household_size        integer not null check (household_size > 0),
  dietary_restrictions  text,
  has_infant            boolean not null default false,
  has_pets              boolean not null default false,

  packed_by             integer references users (id),
  created_at            timestamptz not null default now(),
  ready_at              timestamptz,
  routed_at             timestamptz,
  out_for_delivery_at   timestamptz,
  delivered_at          timestamptz
);

create index requests_status_created_idx on requests (status, created_at);
create index requests_recipient_idx on requests (recipient_id);

create table request_wishlist_items (
  request_id   integer not null references requests (id) on delete cascade,
  rank         smallint not null check (rank between 1 and 3),
  category_id  integer not null references food_categories (id),
  item_name    text not null,
  primary key (request_id, rank)
);

-- d5 routes

create table routes (
  id            serial primary key,
  driver_id     integer references users (id),
  status        route_status not null default 'draft',
  created_by    integer not null references users (id),
  created_at    timestamptz not null default now(),
  assigned_at   timestamptz,
  started_at    timestamptz,
  completed_at  timestamptz,
  check (status = 'draft' or driver_id is not null)
);

create index routes_driver_idx on routes (driver_id);

create table route_stops (
  route_id    integer not null references routes (id) on delete cascade,
  request_id  integer not null unique references requests (id),
  stop_order  integer not null check (stop_order > 0),
  primary key (route_id, stop_order)
);

-- settings

create table app_settings (
  key         text primary key,
  value       text,
  updated_at  timestamptz not null default now()
);

-- status trigger and admin queue

create function enforce_request_status() returns trigger as $$
declare
  old_pos integer := array_position(enum_range(null::request_status), old.status);
  new_pos integer := array_position(enum_range(null::request_status), new.status);
begin
  if old.status = 'delivered' then
    raise exception 'request % is delivered and cannot be changed', old.id;
  end if;
  if new_pos not in (old_pos, old_pos + 1) then
    raise exception 'request % cannot go from % to %', old.id, old.status, new.status;
  end if;
  return new;
end;
$$ language plpgsql;

create trigger request_status_guard
  before update on requests
  for each row execute function enforce_request_status();

create view admin_queue as
select
  r.id,
  r.created_at,
  r.household_size,
  r.dietary_restrictions,
  r.has_infant,
  r.has_pets,
  p.name as preset,
  exists (
    select 1
    from request_wishlist_items w
    join food_categories c on c.id = w.category_id
    where w.request_id = r.id and c.status = 'out'
  ) as has_out_of_stock_item
from requests r
join package_presets p on p.id = r.preset_id
where r.status = 'pending'
order by r.created_at;

-- starter data

insert into food_categories (name) values
  ('produce'), ('meat'), ('dairy'), ('bakery'), ('canned goods'), ('grains & pasta');

insert into app_settings (key, value) values ('max_stops_per_route', null);

insert into package_presets (name, description) values
  ('standard',   'balanced mix for any household'),
  ('no-cook',    'ready-to-eat items, no stove needed'),
  ('dietary',    'built around saved dietary restrictions'),
  ('vegetarian', 'no meat');
