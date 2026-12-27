# Decisions in Access

Core can return a mission decision alongside access requests in the same queue.
Show its question and options separately. Only an explicit option selection
posts the choice and expected digest to the decision answer endpoint.
Neither Allow, Deny nor Approve all can answer a decision. A refreshed queue
after an answer must still show any remaining access requests.
