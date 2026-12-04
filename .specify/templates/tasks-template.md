---

description: "Task list template for feature implementation"
---

# Tasks: [FEATURE NAME]

**Input**: Design documents from `/specs/[###-feature-name]/`

**Prerequisites**: plan.md (required), spec.md (required for user stories), research.md, data-model.md, contracts/

**Tests**: MANDATORY. Principle IV of the constitution requires automated ERT
tests for all core functionality and a regression test for every bug fix. Test
tasks below are not optional; only the specific tests requested by the spec vary.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

## Path Conventions

- **Emacs package**: source files at repository root (`docx.el`,
  `docx-<module>.el`), tests in `test/`, fixtures in `test/fixtures/`
- **Test file naming**: `test/docx-<module>-test.el`, one suite per module
- Paths shown below assume this layout - adjust based on plan.md structure

<!--
  ============================================================================
  IMPORTANT: The tasks below are SAMPLE TASKS for illustration purposes only.

  The /speckit.tasks command MUST replace these with actual tasks based on:
  - User stories from spec.md (with their priorities P1, P2, P3...)
  - Feature requirements from plan.md
  - Entities from data-model.md
  - Endpoints from contracts/

  Tasks MUST be organized by user story so each story can be:
  - Implemented independently
  - Tested independently
  - Delivered as an MVP increment

  Every user story REQUIRES ERT test tasks (Principle IV) and every task that
  changes a public API REQUIRES a CHANGELOG entry (Principles III and VIII).

  DO NOT keep these sample tasks in the generated tasks.md file.
  ============================================================================
-->

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Project initialization and basic structure

- [ ] T001 Create the package skeleton and file layout per implementation plan
- [ ] T002 [P] Write `docx.el` package header (`;;; docx.el --- ...`, Author,
      Version, Package-Requires `((emacs "29.1"))`, Keywords, URL)
- [ ] T003 [P] Configure `Makefile` targets: `test`, `compile`, `lint`, `checkdoc`
- [ ] T004 [P] Configure CI to run ERT in batch mode across supported Emacs versions

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core infrastructure that MUST be complete before ANY user story can be implemented

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

Examples of foundational tasks (adjust based on your project):

- [ ] T005 Define the document model (structs or plists) all stories share
- [ ] T006 [P] Implement archive read/write with platform-isolated process calls
- [ ] T007 [P] Setup the ERT harness and temporary-directory fixtures in `test/`
- [ ] T008 Configure error signaling conventions (`user-error` vs `error`)
- [ ] T009 Create the `docx` customization group and shared `defcustom`s

**Checkpoint**: Foundation ready - user story implementation can now begin in parallel

---

## Phase 3: User Story 1 - [Title] (Priority: P1) 🎯 MVP

**Goal**: [Brief description of what this story delivers]

**Independent Test**: [How to verify this story works on its own]

### Tests for User Story 1 (MANDATORY - Principle IV) ⚠️

> **NOTE: Write these tests FIRST, ensure they FAIL before implementation**

- [ ] T010 [P] [US1] ERT tests for [behavior] in `test/docx-[module]-test.el`
- [ ] T011 [P] [US1] Fixture-based test for [document scenario] in `test/docx-[module]-test.el`

### Implementation for User Story 1

- [ ] T012 [P] [US1] Define [entity/struct] in `docx-[module].el`
- [ ] T013 [P] [US1] Implement [parsing/building step] in `docx-[module].el`
- [ ] T014 [US1] Implement `docx-[command]` (interactive) in `docx.el` (depends on T012, T013)
- [ ] T015 [US1] Add `defcustom` options with `:type`, `:group 'docx`, docstrings
- [ ] T016 [US1] Signal `user-error` for invalid input with actionable messages
- [ ] T017 [US1] Report progress via `message`/`progress-reporter` for slow paths

**Checkpoint**: At this point, User Story 1 should be fully functional and testable independently

---

## Phase 4: User Story 2 - [Title] (Priority: P2)

**Goal**: [Brief description of what this story delivers]

**Independent Test**: [How to verify this story works on its own]

### Tests for User Story 2 (MANDATORY - Principle IV) ⚠️

- [ ] T018 [P] [US2] ERT tests for [behavior] in `test/docx-[module]-test.el`
- [ ] T019 [P] [US2] Regression test for [edge case] in `test/docx-[module]-test.el`

### Implementation for User Story 2

- [ ] T020 [P] [US2] Implement [module responsibility] in `docx-[module].el`
- [ ] T021 [US2] Implement `docx-[command]` (interactive) in `docx.el`
- [ ] T022 [US2] Add docstrings and `;;; Commentary:` for the new module
- [ ] T023 [US2] Integrate with User Story 1 components (if needed)

**Checkpoint**: At this point, User Stories 1 AND 2 should both work independently

---

## Phase 5: User Story 3 - [Title] (Priority: P3)

**Goal**: [Brief description of what this story delivers]

**Independent Test**: [How to verify this story works on its own]

### Tests for User Story 3 (MANDATORY - Principle IV) ⚠️

- [ ] T024 [P] [US3] ERT tests for [behavior] in `test/docx-[module]-test.el`
- [ ] T025 [P] [US3] Test compatibility path or platform isolation in `test/docx-[module]-test.el`

### Implementation for User Story 3

- [ ] T026 [P] [US3] Implement [module responsibility] in `docx-[module].el`
- [ ] T027 [US3] Implement `docx-[command]` (interactive) and autoload it
- [ ] T028 [US3] Update README usage section and CHANGELOG entry

**Checkpoint**: All user stories should now be independently functional

---

[Add more user story phases as needed, following the same pattern]

---

## Phase N: Polish & Cross-Cutting Concerns

**Purpose**: Improvements that affect multiple user stories

- [ ] TXXX [P] Update README installation, configuration, and usage sections
- [ ] TXXX [P] Update `CHANGELOG.md` with added/changed/fixed/removed entries
- [ ] TXXX [P] Add docstrings and `;;; Commentary:` to any file still missing them
- [ ] TXXX [P] Additional ERT tests for paths not covered by story tests
- [ ] TXXX Byte-compile all files and resolve every warning
- [ ] TXXX Run `checkdoc` and `package-lint`; resolve every error
- [ ] TXXX Benchmark hot paths and record results if performance changed
- [ ] TXXX Run quickstart.md validation in a clean `emacs -Q` session
- [ ] TXXX Verify the package installs via `package-install-file`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: No dependencies - can start immediately
- **Foundational (Phase 2)**: Depends on Setup completion - BLOCKS all user stories
- **User Stories (Phase 3+)**: All depend on Foundational phase completion
  - User stories can then proceed in parallel (if staffed)
  - Or sequentially in priority order (P1 → P2 → P3)
- **Polish (Final Phase)**: Depends on all desired user stories being complete

### User Story Dependencies

- **User Story 1 (P1)**: Can start after Foundational (Phase 2) - No dependencies on other stories
- **User Story 2 (P2)**: Can start after Foundational (Phase 2) - May integrate with US1 but should be independently testable
- **User Story 3 (P3)**: Can start after Foundational (Phase 2) - May integrate with US1/US2 but should be independently testable

### Within Each User Story

- Tests MUST be written and FAIL before implementation (Principle IV)
- Document model before parsing, parsing before rendering
- Core implementation before integration
- Story complete before moving to next priority

### Parallel Opportunities

- All Setup tasks marked [P] can run in parallel
- All Foundational tasks marked [P] can run in parallel (within Phase 2)
- Once Foundational phase completes, all user stories can start in parallel (if team capacity allows)
- All tests for a user story marked [P] can run in parallel
- Modules within a story marked [P] can run in parallel
- Different user stories can be worked on in parallel by different team members

---

## Parallel Example: User Story 1

```bash
# Launch all tests for User Story 1 together (always required):
Task: "ERT tests for [behavior] in test/docx-[module]-test.el"
Task: "Fixture-based test for [document scenario] in test/docx-[module]-test.el"

# Launch independent modules for User Story 1 together:
Task: "Define [entity/struct] in docx-[module].el"
Task: "Implement [parsing/building step] in docx-[module].el"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1: Setup
2. Complete Phase 2: Foundational (CRITICAL - blocks all stories)
3. Complete Phase 3: User Story 1
4. **STOP and VALIDATE**: Test User Story 1 independently
5. Deploy/demo if ready

### Incremental Delivery

1. Complete Setup + Foundational → Foundation ready
2. Add User Story 1 → Test independently → Deploy/Demo (MVP!)
3. Add User Story 2 → Test independently → Deploy/Demo
4. Add User Story 3 → Test independently → Deploy/Demo
5. Each story adds value without breaking previous stories

### Parallel Team Strategy

With multiple developers:

1. Team completes Setup + Foundational together
2. Once Foundational is done:
   - Developer A: User Story 1
   - Developer B: User Story 2
   - Developer C: User Story 3
3. Stories complete and integrate independently

---

## Notes

- [P] tasks = different files, no dependencies
- [Story] label maps task to specific user story for traceability
- Each user story should be independently completable and testable
- Verify tests fail before implementing; tests are never optional
- Every bug fix task includes its regression test
- Keep `lexical-binding: t` and the `docx-`/`docx--` prefixes in every new file
- Commit after each task or logical group
- Stop at any checkpoint to validate story independently
- Avoid: vague tasks, same file conflicts, cross-story dependencies that break independence
