# Queued follow-ups under disk pressure

A worker refusing a reservation before job insertion has accepted no work.
Both dispatch paths record a one-minute wait before releasing the claimed
row. The queue retains its original message ID and order. The pump skips
that mission on that worker before claiming or activating a goal, so
repeated ticks do not add transcript errors. A new destination or expiry
permits a new attempt. A restart loses only the delay. The worker always
enforces the disk reserve.

Unknown refusals remain visible. An uncertain submission stays fenced.
AutoPlacementTests exercises RemoteDispatch.tickRemoteFollowupPump with
an idle remote owner, a queued message and a disk refusal, then checks
expiry and scope independently.
