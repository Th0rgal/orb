-- Only the newest status may attest an answer. Do not search past a legacy,
-- malformed, or superseding status for a more convenient completion.
WITH latest AS (
  SELECT seq, CASE WHEN json_valid(payload) THEN payload END AS p
  FROM mission_events
  WHERE mission_id=?1 AND event_type='mission_status_changed' AND seq>0
  ORDER BY seq DESC, id DESC LIMIT 1
)
SELECT json_object(
  'version',1,'mission',m.id,'projection','events',
  'epoch',CAST(m.owner_epoch AS TEXT),'generation',CAST(m.run_generation AS TEXT),
  'job',json_extract(t.p,'$.metadata.answer_job'),'through',?4,'after',?5,
  'terminal',CAST(t.seq AS TEXT),'outcome',json_extract(t.p,'$.metadata.answer_outcome'),
  'message',json_extract(t.p,'$.metadata.answer_sequence')
)
FROM missions m JOIN latest t
WHERE m.id=?1 AND CAST(m.run_generation AS TEXT)=?2 AND CAST(m.state_revision AS TEXT)=?3
  AND m.owner_epoch>0
  AND json_extract(t.p,'$.status')=m.status
  AND json_extract(t.p,'$.metadata.answer_generation')=?2
  AND CASE WHEN m.placement_kind='client' THEN
    json_extract(t.p,'$.metadata.answer_source')='client'
    AND json_type(t.p,'$.metadata.answer_job')='text'
    AND CASE json_extract(t.p,'$.metadata.answer_outcome')
      WHEN 'text' THEN m.status IN ('completed','awaiting_user')
      WHEN 'cancelled' THEN m.status='interrupted'
      WHEN 'failed' THEN m.status='failed'
      WHEN 'incomplete' THEN m.status IN ('completed','awaiting_user','interrupted')
      ELSE 0 END
    AND m.terminal_reason='client_runner' AND COALESCE(m.superseded_by_mission_id,'')=''
    AND EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=m.id AND r.generation=m.run_generation
      AND r.id=json_extract(t.p,'$.metadata.answer_job') AND r.id<>''
      AND r.execution_state='terminal' AND r.terminal_reason='client_runner' AND r.owner_actor_id='orb-client')
  ELSE m.placement_job_id<>'' AND json_extract(t.p,'$.metadata.answer_source') IS NULL
    AND json_extract(t.p,'$.metadata.answer_job')=m.placement_job_id END
  AND json_extract(t.p,'$.metadata.answer_outcome') IN ('text','no_output','failed','cancelled','incomplete')
