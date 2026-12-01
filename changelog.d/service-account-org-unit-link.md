### Fixed

- **Change org unit works for a course that pushes as the service account.** The LEARN tab offered the control on a deployment with a LEARN service account, but saving refused with "Connect your LEARN account first". An instructor with no LEARN key of their own can now link the course. The course keeps its sync identity, and on this path the link is saved only when the service account's key confirms the org unit in LEARN; an org unit it cannot see is refused and nothing changes.
