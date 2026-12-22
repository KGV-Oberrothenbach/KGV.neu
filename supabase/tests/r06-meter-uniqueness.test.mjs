import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';

const migration = await readFile(new URL('../migrations/20261222212455_r06_meter_reading_unique_day_art.sql', import.meta.url), 'utf8');

for (const legacy of [false, true]) {
  test(`R06 unique meter readings: ${legacy ? 'legacy uppercase JEA' : 'fresh enum'}`, async () => {
    const db = new PGlite();
    try {
      await db.exec(`
        CREATE TYPE public.ablesung_art AS ENUM ('normal','ausbau','einbau','jae','jea'${legacy ? ",'JEA'" : ''},'PA','PE');
        CREATE TABLE public.zaehler_ablesung (
          zaehler_id bigint NOT NULL, ablesedatum timestamp NOT NULL,
          art public.ablesung_art NOT NULL, pruefstatus text NOT NULL);
      `);
      await db.exec(migration);
      const put = (art, time = '2026-12-31 10:00', status = 'eingereicht', meter = 1) =>
        db.query('INSERT INTO public.zaehler_ablesung VALUES ($1,$2,$3,$4)', [meter,time,art,status]);
      const rejected = err => err.code === '23505';
      await put('jae');
      await assert.rejects(put('jea'), rejected);
      if (legacy) await assert.rejects(put('JEA'), rejected);
      await put('normal');
      await assert.rejects(put('normal','2026-12-31 18:00'), rejected);
      await put('normal','2026-12-31 18:00','abgelehnt');
      await put('normal','2027-01-01 10:00');
      await put('normal','2026-12-31 10:00','eingereicht',2);
      await put('PA'); await put('PA');
      await put('PE'); await put('PE');
      await db.exec(migration);
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.zaehler_ablesung')).rows[0].n,9);
    } finally { await db.close(); }
  });
}
