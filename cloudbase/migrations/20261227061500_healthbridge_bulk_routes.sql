-- Coexist with v1 for rollback. Only the service may use these RPCs.
CREATE FUNCTION public.healthbridge_ingest_bulk(p_batch jsonb,p_hash text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
 dev text := p_batch->>'device_id';
 eid uuid := (p_batch->>'export_id')::uuid;
 old_hash text;
 n integer := jsonb_array_length(p_batch->'metrics')+jsonb_array_length(p_batch->'workouts');
 removed integer; fresh integer;
BEGIN
 IF length(dev) NOT BETWEEN 1 AND 128 OR length(p_hash)<>64
    OR n+jsonb_array_length(p_batch->'deletions')>10000 THEN
   RAISE EXCEPTION 'Invalid batch' USING ERRCODE='22023';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('healthbridge:' || dev,0));
 SELECT body_hash INTO old_hash FROM public.healthbridge_batches
 WHERE device_id=dev AND export_id=eid;
 IF FOUND THEN
   IF old_hash<>p_hash THEN RAISE EXCEPTION 'Export conflict' USING ERRCODE='23505'; END IF;
   RETURN jsonb_build_object('ok',true,'received',n,'duplicates',n,'deleted',0);
 END IF;
 IF n=0 AND jsonb_array_length(p_batch->'deletions')=0 THEN
   RETURN jsonb_build_object('ok',true,'received',0,'duplicates',0,'deleted',0);
 END IF;
 INSERT INTO public.healthbridge_batches(device_id,export_id,body_hash,generated_at,
   timezone,source,schema_version,date_range,metric_count,workout_count)
 VALUES(dev,eid,p_hash,(p_batch->>'generated_at')::timestamptz,p_batch->>'timezone',
   p_batch->>'source',(p_batch->>'schema_version')::integer,p_batch->'date_range',
   jsonb_array_length(p_batch->'metrics'),jsonb_array_length(p_batch->'workouts'));

 -- An edit may delete and replace a record together. Only standalone deletes are final.
 WITH replacements AS (
   SELECT 'metric' AS kind,value->>'id' AS id FROM jsonb_array_elements(p_batch->'metrics')
   UNION ALL
   SELECT 'workout',value->>'id' FROM jsonb_array_elements(p_batch->'workouts')
 ), gone AS (
   SELECT kind,id FROM jsonb_to_recordset(p_batch->'deletions') d(kind text,id text)
   EXCEPT SELECT kind,id FROM replacements
 )
 INSERT INTO public.healthbridge_deletions(device_id,kind,id)
 SELECT dev,kind,id FROM gone ON CONFLICT DO NOTHING;

 DELETE FROM public.healthbridge_records r
 USING jsonb_to_recordset(p_batch->'deletions') d(kind text,id text)
 WHERE r.device_id=dev AND r.kind=d.kind AND r.id=d.id;
 GET DIAGNOSTICS removed = ROW_COUNT;

 WITH incoming AS (
   SELECT 'metric' AS kind,value AS item,ord FROM
     jsonb_array_elements(p_batch->'metrics') WITH ORDINALITY x(value,ord)
   UNION ALL
   SELECT 'workout',value,ord FROM
     jsonb_array_elements(p_batch->'workouts') WITH ORDINALITY x(value,ord)
 ), latest AS (
   SELECT DISTINCT ON (kind,item->>'id') kind,item->>'id' AS id,item
   FROM incoming ORDER BY kind,item->>'id',ord DESC
 ), eligible AS MATERIALIZED (
   SELECT l.* FROM latest l WHERE NOT EXISTS (
     SELECT FROM public.healthbridge_deletions d
     WHERE d.device_id=dev AND d.kind=l.kind AND d.id=l.id)
 ), written AS (
   INSERT INTO public.healthbridge_records(device_id,kind,id,sample_type,start_at,end_at,
     timezone,record,export_id)
   SELECT dev,kind,id,coalesce(item->>'type',item->>'activity_type'),
     (item->>'start_at')::timestamptz,(item->>'end_at')::timestamptz,
     p_batch->>'timezone',item,eid FROM eligible
   ON CONFLICT(device_id,kind,id) DO UPDATE SET
     sample_type=excluded.sample_type,start_at=excluded.start_at,end_at=excluded.end_at,
     timezone=excluded.timezone,record=excluded.record,export_id=excluded.export_id
   RETURNING kind,id
 )
 SELECT count(*) INTO fresh FROM written w WHERE NOT EXISTS (
   SELECT FROM public.healthbridge_records r
   WHERE r.device_id=dev AND r.kind=w.kind AND r.id=w.id);
 RETURN jsonb_build_object('ok',true,'received',n,'duplicates',n-fresh,'deleted',removed);
END $$;
REVOKE ALL ON FUNCTION public.healthbridge_ingest_bulk(jsonb,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.healthbridge_ingest_bulk(jsonb,text) TO service_role;

-- Optimistic concurrency for upstream route transactions across stateless instances.
CREATE TABLE public.healthbridge_route_versions (
 device_id text PRIMARY KEY, revision bigint NOT NULL DEFAULT 0
);
CREATE TABLE public.healthbridge_route_rows (
 device_id text NOT NULL, kind text NOT NULL, row_key text NOT NULL, body jsonb NOT NULL,
 PRIMARY KEY (device_id,kind,row_key),
 CHECK(kind IN ('route','part','receipt','deletion')),
 CHECK(body->>'device_id'=device_id)
);
CREATE INDEX healthbridge_route_lookup ON public.healthbridge_route_rows
 (device_id,(body->>'route_id'),(body->>'export_id'));
CREATE INDEX healthbridge_route_workout ON public.healthbridge_route_rows
 ((body->>'workout_id')) WHERE kind='route';
ALTER TABLE public.healthbridge_route_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.healthbridge_route_rows ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.healthbridge_route_versions,public.healthbridge_route_rows
 FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.healthbridge_route_snapshot(p_device text,p_route text,p_export text,
 p_deleted text[]) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public AS $$
 SELECT jsonb_build_object('revision',coalesce((SELECT revision
   FROM public.healthbridge_route_versions WHERE device_id=p_device),0),
   'rows',coalesce(jsonb_agg(jsonb_build_object('kind',kind,'key',row_key,'body',
   CASE WHEN kind='route' OR (kind='part' AND body->>'route_id'=ANY(p_deleted)
     AND (body->>'route_id' IS DISTINCT FROM p_route OR body->>'export_id'<>p_export))
   THEN jsonb_set(body,'{points}','[]'::jsonb) ELSE body END)), '[]'::jsonb))
 FROM public.healthbridge_route_rows WHERE device_id=p_device AND (
   (kind='route' AND (body->>'route_id'=p_route OR body->>'route_id'=ANY(p_deleted))) OR
   (kind IN ('part','receipt') AND body->>'route_id'=p_route AND body->>'export_id'=p_export) OR
   (kind='part' AND body->>'route_id'=ANY(p_deleted)) OR
   (kind='deletion' AND body->>'export_id'=p_export))
$$;

CREATE FUNCTION public.healthbridge_route_commit(p_device text,p_revision bigint,
 p_remove jsonb,p_put jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public AS $$
BEGIN
 INSERT INTO public.healthbridge_route_versions(device_id) VALUES(p_device)
 ON CONFLICT DO NOTHING;
 UPDATE public.healthbridge_route_versions SET revision=revision+1
 WHERE device_id=p_device AND revision=p_revision;
 IF NOT FOUND THEN RETURN '{"ok":false}'::jsonb; END IF;
 DELETE FROM public.healthbridge_route_rows r
 USING jsonb_to_recordset(p_remove) d(kind text,key text)
 WHERE r.device_id=p_device AND r.kind=d.kind AND r.row_key=d.key;
 INSERT INTO public.healthbridge_route_rows(device_id,kind,row_key,body)
 SELECT p_device,kind,key,body FROM jsonb_to_recordset(p_put) i(kind text,key text,body jsonb)
 ON CONFLICT(device_id,kind,row_key) DO UPDATE SET body=excluded.body;
 RETURN '{"ok":true}'::jsonb;
END $$;

CREATE FUNCTION public.healthbridge_route_list(p_workout text,p_device text)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
 SELECT jsonb_build_object('items',coalesce(jsonb_agg(body ORDER BY device_id,body->>'route_id'),
   '[]'::jsonb)) FROM public.healthbridge_route_rows WHERE kind='route'
 AND body->>'workout_id'=p_workout AND (p_device IS NULL OR device_id=p_device)
$$;
REVOKE ALL ON FUNCTION public.healthbridge_route_snapshot(text,text,text,text[]),
 public.healthbridge_route_commit(text,bigint,jsonb,jsonb),public.healthbridge_route_list(text,text)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.healthbridge_route_snapshot(text,text,text,text[]),
 public.healthbridge_route_commit(text,bigint,jsonb,jsonb),public.healthbridge_route_list(text,text)
 TO service_role;
