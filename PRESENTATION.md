# Demo Presentation — "We Built It So It Can't Lose Track of Itself"

10 minutes. 5 sections. Failure Stories angle.

Core narrative: every other pair will show "here's what we built." We show "here's what breaks, and why ours recovers." Each technical decision is motivated by a near-miss.

---

## Slide Deck Outline

### SECTION 1 — Project Overview (1.5 min)
**Presenter: ___**

**Slide 1: Title**
- TED Search — CI/CD Bootcamp
- Itai & [partner]
- One line: "A pipeline that heals itself"

**Slide 2: What is TED Search**
- Spring Boot app that searches TED Talks
- Nginx reverse proxy + Memcached caching layer
- The app is simple on purpose — the system around it is the project

> SPEAKER NOTE: "The app itself is 3 containers and a search bar. What we're presenting today is the infrastructure and pipeline that builds, tests, deploys, and cleans up after itself — without human intervention."

**Slide 3: How we split the work**
- [Fill in: who owned what]
- Key: we both touched the pipeline — nobody could hide behind "that's my partner's part"

---

### SECTION 2 — Technical Architecture (2.5 min)
**Presenter: ___**

**Slide 4: Container Topology** (Lucidchart diagram)
- 3 containers: Nginx → Spring Boot → Memcached
- Green arrow = cache hit (~5ms), Red arrow = cache miss (~770ms)
- Same compose file runs locally and on EC2

> SPEAKER NOTE: "This is the same diagram for local dev and AWS. The only difference is where the images come from — local builds vs ECR pulls. We made that decision early so there's one compose definition, not two that drift apart."

**Slide 5: AWS Infrastructure** (Lucidchart diagram)
- VPC → public subnet → security groups → EC2 → pulls from ECR
- **Highlight the S3 state file** — draw it prominently, not as an afterthought
- Show: permanent env (state key `terraform/itai/...`) vs CI env (state key `terraform/ci/ted-search-<N>/...`)

> SPEAKER NOTE: "Most diagrams put the state file in the corner. We put it in the center because it's the thing that makes cleanup possible. Every ephemeral environment gets its own isolated state key. The naming convention is the keystone — everything downstream depends on it."

**Slide 6: Terraform Modules**
- 4 modules: VPC, Security, IAM, EC2
- CloudWatch in a separate `terraform-shared/` (persistent across builds)
- Why modular: the same modules serve both permanent and ephemeral environments — only the tfvars change

> SPEAKER NOTE: "We didn't build two Terraform configs. We built one and parameterized it. The CI pipeline generates a tfvars file per build and inits with a unique state key. That's it — same modules, different inputs."

---

### SECTION 3 — CI/CD Pipeline (2 min)
**Presenter: ___**

**Slide 7: Pipeline Flow** (Lucidchart diagram)
- Show the full Jenkinsfile stages as a horizontal flow
- Branch point: after Push to ECR, `main` always provisions, `feature/*` only with `#test`
- Two cron jobs floating above as a separate independent timeline

> SPEAKER NOTE: "This is one Jenkinsfile. The branch-aware provisioning is a single `when` expression. We didn't want feature branches burning EC2 time on every commit — only when the developer explicitly says 'this is ready for an end-to-end check' by putting #test in the commit message."

**Slide 8: "What If It Breaks?" — The Failure Stories**
This is the differentiator slide. Show 3 failures, each with: Problem → What Happened → Our Fix.

| # | What if... | What we saw | Fix |
|---|-----------|-------------|-----|
| 1 | Two builds run at once? | Container names collide, one build kills the other's stack | Container suffix = `BUILD_NUMBER`, unique host ports (`10000 + BUILD_NUMBER`) |
| 2 | A build is aborted mid-`terraform apply`? | Orphaned EC2 instance running forever, costing money | Cleanup cron reconstructs destroy from AWS tags alone |
| 3 | `terraform destroy` targets the wrong state? | Could destroy the permanent environment instead of the test one | Re-init with the correct state key in `post { always }` before any destroy |

> SPEAKER NOTE: "These aren't hypothetical. Number 1 happened on build 7. Number 3 almost happened — we caught it in code review. We didn't just build a pipeline that works. We built one that survives when things go wrong at 2am and nobody is watching."

**Slide 9: Self-Healing — The Cleanup Job**
- Monitor: every 30 min, reports to Slack
- Cleanup: every hour, destroys orphans
- The key insight: it needs NOTHING from Jenkins history. It queries EC2 tags → extracts build number from name → reconstructs state key → runs `terraform destroy`
- Show the real Slack notification screenshot

> SPEAKER NOTE: "This is the part I'm most proud of. Jenkins can crash. The build can be aborted. The agent can go offline. None of that matters — the cleanup job looks at AWS reality, not Jenkins memory. If an EC2 instance is tagged `ted-search-test-<N>` and it's older than an hour, it dies. That's it."

---

### SECTION 4 — Live Demo (3 min)
**Presenter: ___**

Demo flow — rehearse this with a timer:

1. **(30s) Show the running app** — open TED Search in browser, do a search, show it works
2. **(30s) Cache comparison** — the money shot
   - Query `/api/summary` → ~770ms (uncached)
   - Same query again → ~5ms (cached)
   - Show the comparison output from the test script
3. **(60s) Trigger a Jenkins build**
   - `git commit --allow-empty -m "demo build #test"` and push
   - Switch to Jenkins UI — show the build kicking off
   - While it runs, walk through the stages: "Build, test, push, provision, remote test"
   - Don't wait for it to finish — narrate what each stage does while it progresses
4. **(30s) Show AWS resources**
   - Terminal: `bash scripts/find-test-environments.sh report`
   - Show the real output with instance names, ages, status
   - "This is exactly what the monitor cron sees every 30 minutes"
5. **(30s) Show costs**
   - AWS Cost Explorer or just the table from DEPLOYMENT.md
   - "A full day of 10 builds costs about 10 cents in EC2 time. The Jenkins host is $6.50/month."

> SPEAKER NOTE for timing: "If the build hasn't finished by the time you need to move on, say: 'This takes about 4 minutes total. Rather than watching it, let me show you what the end state looks like on an environment that's already running.' Switch to the pre-existing environment."

**Fallback plan**: If Jenkins is down or the build fails live, have screenshots of a successful build ready. Say "technical failures happen — here's what it looks like when it works, and we can show the code that makes it work."

---

### SECTION 5 — Retrospective (1 min)
**Presenter: ___**

**Slide 10: Challenges & Solutions**

| Challenge | How we solved it |
|-----------|-----------------|
| `jq` not installed in Jenkins container | Rewrote discovery script to use only AWS CLI `--query` + `--output text` — zero external dependencies |
| Concurrent builds destroying each other | Per-build container names, compose projects, host ports, and Terraform state keys |
| Hardcoded values that silently break on fork | Derived everything dynamically (account ID from ECR URL, state key from build number) |

**Slide 11: Key Learnings**
- "Working" and "production-ready" are separated by edge cases, not features
- The naming convention is the most important design decision — everything downstream depends on it
- Monitoring and cleanup aren't afterthoughts — they're what make auto-provisioning safe

**Slide 12: What We'd Improve**
- Blue-green deployment (zero-downtime cutover)
- Pipeline for the pipeline (Terraform for the Jenkins host itself)
- ECR lifecycle policies (images accumulate forever right now)
- Uncomment the per-build destroy and make cleanup the backup, not the primary

> SPEAKER NOTE: "If I had one more week, I'd make the pipeline fully self-bootstrapping — right now the Jenkins host is the one thing you still set up by hand. Everything else, from VPC to cleanup, is automated."

---

## Rehearsal Checklist

- [ ] Time each section with a stopwatch — 10 minutes goes fast
- [ ] Both presenters know which sections are theirs
- [ ] Pre-existing test environment is running (don't depend on the live build finishing)
- [ ] Browser tabs pre-opened: TED Search app, Jenkins dashboard, AWS Console (EC2)
- [ ] Terminal ready with: `scripts/find-test-environments.sh report`, the `git commit` command, cache comparison
- [ ] Slack channel open to show real monitor/cleanup notifications
- [ ] Screenshots of a successful build as fallback
- [ ] Test the projector/screen share before your slot

## Slide Design Notes

- Use 4-color palette consistently across all diagrams: **blue** = compute, **orange** = storage/state, **green** = success/cache hit, **red** = failure/cleanup
- Minimal text on slides — the diagrams do the talking, you do the narrating
- Failure Stories slide (slide 8) is the anchor — make it visually distinct (darker background? red accents?)
- Put the real Slack screenshots in — they prove it's not a mock-up