-- Allow a serial-letter user to read the complete definition of a visible template.
-- No management permission, write policy, or table grant is changed.
create policy fr209_serial_template_field_read
on public.serienbrief_vorlage_exportfeld
for select to authenticated
using (
  (select public.ap02_has_effective_right('serienbrief.erstellen'))
  and exists (
    select 1 from public.serienbrief_vorlage v
    where v.id = serienbrief_vorlage_exportfeld.serienbrief_vorlage_id
  )
);

create policy fr209_serial_template_freefield_read
on public.serienbrief_vorlage_freifeld
for select to authenticated
using (
  (select public.ap02_has_effective_right('serienbrief.erstellen'))
  and exists (
    select 1 from public.serienbrief_vorlage v
    where v.id = serienbrief_vorlage_freifeld.serienbrief_vorlage_id
  )
);
