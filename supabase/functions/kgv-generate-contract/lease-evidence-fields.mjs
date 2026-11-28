// Render only the frozen, structured evidence of the prepared contract.
const kinds = ['kleingartenordnung', 'beitragsordnung', 'arbeitsordnung'];
const clean = value => typeof value === 'string' ? value.trim() : '';
const positiveId = value => Number.isSafeInteger(value) && value > 0;
const isoDate = value => /^\d{4}-\d{2}-\d{2}$/.test(clean(value)) && !Number.isNaN(Date.parse(value)) && new Date(value).toISOString().slice(0,10) === value;
const dateFormatter = new Intl.DateTimeFormat('de-DE', { day:'2-digit', month:'2-digit', year:'numeric', timeZone:'Europe/Berlin' });
export function buildLeaseEvidenceFields(snapshot, { required = false } = {}) {
  const values = { kgo_fassung: '' };
  for (const kind of kinds) { values[`anlage_${kind}`] = ''; values[`nachweis_${kind}`] = ''; }
  if (snapshot == null && !required) return values;
  if (!Array.isArray(snapshot) || snapshot.length !== kinds.length) throw new Error('Unvollständiger Pachtvertrags-Unterlagennachweis.');
  for (const kind of kinds) {
    const matching = snapshot.filter(item => item?.dokumenttyp === kind);
    if (matching.length !== 1) throw new Error('Fehlender oder mehrfacher Unterlagentyp.');
    const item = matching[0];
    const version = clean(item.fassung);
    const at = clean(item.bereitgestellt_am);
    if (!/^\d{4}-\d{2}-\d{2}(?:T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2}))?$/.test(at) || !isoDate(at.slice(0,10)) || !Number.isFinite(Date.parse(at))) throw new Error('Ungültiger Bereitstellungszeitpunkt.');
    const mode = item.bereitstellungsart;
    if (mode !== 'digital' && mode !== 'papier') throw new Error('Unbekannte Bereitstellungsart.');
    if (mode === 'digital' && (!version || !positiveId(item.vereinsdokument_fassung_id) || !positiveId(item.bereitstellung_id) || !isoDate(item.gueltig_ab))) throw new Error('Digitaler Unterlagennachweis ist unvollständig.');
    if (/[\r\n\x00-\x1f]/.test(version)) throw new Error('Ungültige Fassungsbezeichnung.');
    values[`anlage_${kind}`] = 'true';
    values[`nachweis_${kind}`] = `${version ? 'Fassung: '+version : 'Fassung nicht dokumentiert'}\n${mode === 'digital' ? 'Digital bereitgestellt' : 'Papier übergeben'}: ${dateFormatter.format(new Date(at))}`;
    if (kind === 'kleingartenordnung') {
      // Do not substitute the effective date for an undocumented version date.
      const match = version.match(/^(\d{2})\.(\d{2})\.(\d{4})$/);
      values.kgo_fassung = match && isoDate(`${match[3]}-${match[2]}-${match[1]}`) ? version : isoDate(version) ? version.split('-').reverse().join('.') : 's. Abs. 09';
    }
  }
  return values;
}
