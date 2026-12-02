SELECT 'AP09H_'||string_agg(version,',' ORDER BY version)||'_END' AS marker FROM supabase_migrations.schema_migrations;
