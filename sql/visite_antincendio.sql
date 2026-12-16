-- Manutenzione Smart | Visite ditta antincendio
-- Installazione additiva: non modifica impianti, adempimenti o scadenze esistenti.
-- Eseguire una volta nel SQL Editor del progetto Supabase corretto.
begin;

create table if not exists public.visite_antincendio (
  id uuid primary key default gen_random_uuid(),
  edificio_id uuid references public.edifici(id) on delete restrict,
  attivita text not null default 'Controllo presidi antincendio' check (length(btrim(attivita)) between 1 and 180),
  ditta text not null check (length(btrim(ditta)) between 1 and 180),
  frequenza_mesi integer not null check (frequenza_mesi in (0, 3, 4, 6, 12, 24)),
  data_programmata date not null,
  stato text not null default 'Programmata' check (stato in ('Programmata','Eseguita','Annullata')),
  data_eseguita date,
  verbale text,
  anomalie text,
  note text,
  precedente_id uuid unique references public.visite_antincendio(id) on delete restrict,
  registrato_da uuid references auth.users(id) on delete set null,
  registrato_il timestamptz,
  created_at timestamptz not null default now(),
  aggiornata_il timestamptz not null default now(),
  check ((stato = 'Eseguita') = (data_eseguita is not null)),
  check (precedente_id is null or precedente_id <> id)
);

create index if not exists visite_antincendio_programmate_idx
on public.visite_antincendio(data_programmata) where stato = 'Programmata';

-- Evita doppie registrazioni della stessa visita ancora programmata.
create unique index if not exists visite_antincendio_no_doppioni_idx
on public.visite_antincendio ((coalesce(edificio_id,'00000000-0000-0000-0000-000000000000'::uuid)), (lower(btrim(attivita))), (lower(btrim(ditta))), data_programmata)
where stato = 'Programmata';

alter table public.visite_antincendio enable row level security;
revoke all on public.visite_antincendio from public, anon, authenticated;
grant select, insert, update on public.visite_antincendio to authenticated;

drop policy if exists visite_antincendio_lettura on public.visite_antincendio;
create policy visite_antincendio_lettura on public.visite_antincendio
for select to authenticated
using ((auth.jwt()->'app_metadata'->>'app_role') in ('admin','manutentore','direzione'));

drop policy if exists visite_antincendio_inserimento on public.visite_antincendio;
create policy visite_antincendio_inserimento on public.visite_antincendio
for insert to authenticated
with check ((auth.jwt()->'app_metadata'->>'app_role') = 'admin');

drop policy if exists visite_antincendio_aggiornamento on public.visite_antincendio;
create policy visite_antincendio_aggiornamento on public.visite_antincendio
for update to authenticated
using ((auth.jwt()->'app_metadata'->>'app_role') = 'admin')
with check ((auth.jwt()->'app_metadata'->>'app_role') = 'admin');

create or replace function public.visite_antincendio_timestamp()
returns trigger language plpgsql security invoker set search_path = ''
as $$
begin
  new.aggiornata_il := clock_timestamp();
  return new;
end;
$$;
drop trigger if exists visite_antincendio_aggiorna_timestamp on public.visite_antincendio;
create trigger visite_antincendio_aggiorna_timestamp
before update on public.visite_antincendio for each row
execute function public.visite_antincendio_timestamp();

-- Chiusura e creazione della prossima visita nella stessa transazione.
create or replace function public.registra_visita_antincendio(
  p_id uuid, p_versione timestamptz, p_data date,
  p_prossima date, p_verbale text, p_anomalie text
) returns uuid
language plpgsql security invoker set search_path = ''
as $$
declare
  v public.visite_antincendio%rowtype;
  nuova_id uuid;
begin
  if coalesce(auth.jwt()->'app_metadata'->>'app_role','') <> 'admin' then
    raise exception 'Operazione non autorizzata';
  end if;
  select * into v from public.visite_antincendio where id = p_id for update;
  if not found or v.stato <> 'Programmata' or v.aggiornata_il is distinct from p_versione then
    raise exception 'Visita già aggiornata: ricaricare l’elenco';
  end if;
  if p_data is null or p_data > (now() at time zone 'Europe/Rome')::date then
    raise exception 'Inserire la data effettiva non futura della visita';
  end if;
  if v.frequenza_mesi > 0 and (p_prossima is null or p_prossima <= p_data) then
    raise exception 'Indicare una prossima data successiva alla visita effettuata';
  end if;
  if v.frequenza_mesi = 0 and p_prossima is not null then
    raise exception 'Una visita senza cadenza non genera una visita successiva';
  end if;
  update public.visite_antincendio
    set stato = 'Eseguita', data_eseguita = p_data, verbale = nullif(btrim(p_verbale),''),
        anomalie = nullif(btrim(p_anomalie),''), registrato_da = auth.uid(), registrato_il = now()
    where id = p_id;
  if v.frequenza_mesi > 0 then
    insert into public.visite_antincendio(edificio_id,attivita,ditta,frequenza_mesi,data_programmata,note,precedente_id)
    values (v.edificio_id,v.attivita,v.ditta,v.frequenza_mesi,p_prossima,v.note,v.id)
    returning id into nuova_id;
  end if;
  return nuova_id;
end;
$$;
revoke all on function public.registra_visita_antincendio(uuid,timestamptz,date,date,text,text) from public, anon;
grant execute on function public.registra_visita_antincendio(uuid,timestamptz,date,date,text,text) to authenticated;

notify pgrst, 'reload schema';
commit;
