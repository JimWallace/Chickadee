### Changed

- **Mutation batch 147: the LEARN group sync after a first sign-in, and course repository access on GitHub.** New tests in `LearnGroupClaimSyncTests` pin the gate's wait, a cancelled wait, the second read of the course and its group set before the run, and the archived and empty-org-unit refusals. New tests in `GitHubCourseRepositoryTests` pin the template order, a failed invitation after the removal of an earlier account, and the course repositories that linking an account leaves alone. No product code changed.
