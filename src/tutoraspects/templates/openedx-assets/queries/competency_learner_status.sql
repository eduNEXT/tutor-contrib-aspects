-- One row per learner x competency x course the learner is enrolled in that
-- assesses the competency. Learners with a status but no such enrollment get one
-- row with an empty course.
--
-- Aspects never derives a status that openedx-core doesn't store:
-- - competency_status is the learner's competency-level status from core:
-- Demonstrated, Partially Attempted or Available (no row). Core never stores
-- AttemptedNotDemonstrated per competency, because the learner can still
-- demonstrate it in another course.
-- - course_status is the learner's status in that row's course, from the
-- course-level criteria group: all four states, Not Demonstrated included.
-- - status is what the charts show: the per-course status. A learner who
-- demonstrated a competency in one course and not in another shows both
-- statuses, one per course row. These rows show competency_status instead:
-- - rows without a course
-- - a parent competency with no assessments of its own in the row's course: it
-- has no course status, core rolls it up from its sub-competencies
-- - a parent competency core marked Demonstrated: core demonstrates a parent
-- once every sub-competency is, whatever its own assessments, and that wins
-- - status_rank orders the statuses by effort: Available (1), Partially
-- Attempted (2), Not Demonstrated (3), Demonstrated (4).
-- - first_status_at, mastered_at and first_attempt_at follow the status shown:
-- per course, or the competency's when the row shows competency_status.
-- - first_attempt_at is the earliest of the learner's first graded answer on the
-- competency's content, first criterion judgement and first course status.
-- Viewing content doesn't count.
with
    competency_taxonomies as (
        select id as taxonomy_id
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_taxonomies final
        where taxonomy_type = 'competency'
    ),
    competencies as (
        select
            id as tag_id,
            taxonomy as taxonomy_id,
            value as competency,
            -- The platform's lineage ends with the tag itself; make sure it does.
            arrayDistinct(
                arrayPushBack(JSONExtract(lineage, 'Array(String)'), value)
            ) as lineage_values,
            arrayStringConcat(lineage_values, ' > ') as competency_path,
            -- Leaf competencies have no sub-competencies; parents roll up from them.
            if(
                id in (
                    select parent
                    from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_tags
                    where parent != 0
                ),
                'Parent',
                'Leaf'
            ) as competency_level
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_tags
        where taxonomy in (select taxonomy_id from competency_taxonomies)
    ),
    competency_ancestors as (
        -- Each competency paired with itself and every ancestor, so content
        -- tagged with a child also counts for its parents.
        select c.tag_id as tag_id, ancestor.tag_id as ancestor_tag_id
        from
            (
                select tag_id, taxonomy_id, ancestor_value
                from competencies array
                join lineage_values as ancestor_value
            ) as c
        inner join
            competencies as ancestor
            on ancestor.taxonomy_id = c.taxonomy_id
            and ancestor.competency = c.ancestor_value
    ),
    tagged_content as (
        -- Content tagged with a competency, or with any of its descendants.
        select distinct object_tag.object_id as object_id, a.ancestor_tag_id as tag_id
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_object_tags as object_tag
        inner join
            competencies as c
            on c.taxonomy_id = object_tag.taxonomy
            and c.competency = object_tag._value
        inner join competency_ancestors as a on a.tag_id = c.tag_id
    ),
    competency_courses as (
        -- The course key of a tagged course or block. Also accepts block ids that
        -- embed the whole course key (block-v1:course-v1:Org+Course+Run+type@...),
        -- as xapi-db-load's fake blocks do.
        select distinct
            tag_id,
            if(
                startsWith(object_id, 'course-v1:'),
                object_id,
                concat(
                    'course-v1:',
                    extract(
                        object_id,
                        '^block-v1:(?:course-v1:)?([^+]+[+][^+]+[+][^+]+)[+]type@'
                    )
                )
            ) as course_key
        from tagged_content
        where
            startsWith(object_id, 'course-v1:')
            or match(
                object_id, '^block-v1:(?:course-v1:)?[^+]+[+][^+]+[+][^+]+[+]type@'
            )
    ),
    learner_competency_courses as (
        -- Enrollments come from the event sink, not from xAPI: a learner who
        -- enrolled before xAPI collection started has no registered event.
        select
            enrollment.org as org,
            cc.course_key as course_key,
            enrollment.actor_id as actor_id,
            cc.tag_id as tag_id
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_course_enrollment
            as enrollment
        inner join competency_courses as cc on cc.course_key = enrollment.course_key
        where enrollment.enrollment_status = 'registered'
    ),
    statuses as (
        -- Latest status per learner x competency. created is the first status.
        -- openedx-core only raises statuses today, so on a Demonstrated row
        -- modified is the mastery date.
        select actor_id, tag_id, status_id, created, modified
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_status final
    ),
    course_statuses as (
        -- Latest status per learner x competency x course run.
        select actor_id, tag_id, course_key, status_id, created, modified
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_course_status final
    ),
    live_criteria as (
        select id as criterion_id, tag_id, course_key
        from {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_most_recent_competency_criteria final
        where archived = 0
    ),
    criteria_counts as (
        -- How many live criteria (assessments) each competency has in each course.
        select tag_id, course_key, count() as assessments_total
        from live_criteria
        group by tag_id, course_key
    ),
    learner_criteria as (
        -- Per learner, competency and course: criteria core judged met and not met.
        select
            s.actor_id as actor_id,
            c.tag_id as tag_id,
            c.course_key as course_key,
            countIf(s.status_id = 30) as assessments_met,
            countIf(s.status_id = 10) as assessments_below,
            -- Core only judges a criterion after a graded attempt, so the first
            -- judgement is an attempt too, even without a problem xAPI statement.
            min(s.created) as first_judged_at
        from
            {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_learner_most_recent_competency_criterion_status
            as s final
        inner join live_criteria as c on c.criterion_id = s.criterion_id
        group by s.actor_id, c.tag_id, c.course_key
    ),
    learner_course_competencies as (
        -- Enrolled courses, plus any course where the learner has a course-level
        -- status, so a status still shows if the enrollment is missing or inactive.
        select org, course_key, actor_id, tag_id
        from learner_competency_courses
        union distinct
        select
            coalesce(
                get_org_from_course_url(course_key),
                get_org_from_ccx_course_url(course_key),
                ''
            ) as org,
            course_key,
            actor_id,
            tag_id
        from course_statuses
    ),
    learner_competencies as (
        select org, course_key, actor_id, tag_id
        from learner_course_competencies
        union distinct
        select '' as org, '' as course_key, actor_id, tag_id
        from statuses
        where
            (actor_id, tag_id)
            not in (select actor_id, tag_id from learner_course_competencies)
    ),
    first_activity as (
        -- First graded answer, per course, on content tagged with the competency:
        -- a problem that is itself tagged, or sits inside a tagged section or
        -- subsection. Only the problem `evaluated` statements count (the learner
        -- submitted an answer and it was scored). Viewing content does not count,
        -- and neither do subsection `earned` statements: a forced regrade emits
        -- those, at 0%, for subsections the learner never attempted.
        select
            events.actor_id as actor_id,
            tagged_content.tag_id as tag_id,
            events.course_key as course_key,
            min(events.emission_time) as first_activity_at
        from
            (
                -- The block id, without any trailing path such as /answer.
                select
                    actor_id,
                    course_key,
                    extract(object_id, '/xblock/([^/]+)') as block_id,
                    emission_time
                from {{ ASPECTS_XAPI_DATABASE }}.grading_events
                where
                    verb_id = 'https://w3id.org/xapi/acrossx/verbs/evaluated'
                    and position(object_id, '/xblock/') > 0
                    and actor_id in (select actor_id from learner_competencies)
            ) as events
        inner join
            (
                select
                    block_id,
                    arrayJoin(
                        [block_id, subsection_block_id, section_block_id]
                    ) as container_id
                from {{ DBT_PROFILE_TARGET_DATABASE }}.dim_course_blocks
            ) as blocks
            on blocks.block_id = events.block_id
        inner join tagged_content on tagged_content.object_id = blocks.container_id
        group by events.actor_id, tagged_content.tag_id, events.course_key
    ),
    learner_rows as (
        select
            lc.org as org,
            lc.course_key as course_key,
            lc.actor_id as actor_id,
            lc.tag_id as tag_id,
            s.status_id as competency_status_id,
            cs.status_id as course_status_id,
            -- See status in the header. Missing joins come out as 0.
            lc.course_key = ''
            or (
                comp.competency_level = 'Parent'
                and (cc.assessments_total = 0 or s.status_id = 30)
            ) as uses_competency_status,
            -- Dates follow the status shown: per course, or the competency's.
            if(uses_competency_status, s.status_id, cs.status_id) as status_id,
            if(uses_competency_status, s.created, cs.created) as created,
            if(uses_competency_status, s.modified, cs.modified) as modified
        from learner_competencies as lc
        inner join competencies as comp on comp.tag_id = lc.tag_id
        left join statuses as s on s.actor_id = lc.actor_id and s.tag_id = lc.tag_id
        left join
            course_statuses as cs
            on cs.actor_id = lc.actor_id
            and cs.tag_id = lc.tag_id
            and cs.course_key = lc.course_key
        left join
            criteria_counts as cc
            on cc.tag_id = lc.tag_id
            and cc.course_key = lc.course_key
    )

select
    lr.org as org,
    lr.course_key as course_key,
    names.course_name as course_name,
    lr.actor_id as actor_id,
    lr.tag_id as tag_id,
    c.competency as competency,
    c.competency_path as competency_path,
    c.competency_level as competency_level,
    c.taxonomy_id as taxonomy_id,
    multiIf(
        lr.competency_status_id = 30,
        'Demonstrated',
        lr.competency_status_id = 20,
        'Partially Attempted',
        'Available'
    ) as competency_status,
    multiIf(
        lr.course_status_id = 30,
        'Demonstrated',
        lr.course_status_id = 20,
        'Partially Attempted',
        lr.course_status_id = 10,
        'Not Demonstrated',
        'Available'
    ) as course_status,
    if(lr.uses_competency_status, competency_status, course_status) as status,
    multiIf(
        status = 'Demonstrated',
        4,
        status = 'Not Demonstrated',
        3,
        status = 'Partially Attempted',
        2,
        1
    ) as status_rank,
    if(lr.status_id = 0, null, lr.created) as first_status_at,
    if(lr.status_id = 30, lr.modified, null) as mastered_at,
    -- The earliest of: first graded answer, first criterion judgement, first
    -- course status. Missing ones come out of the left joins as the epoch.
    if(
        empty(
            arrayFilter(
                x -> x > toDateTime64(0, 6),
                [
                    toDateTime64(fa.first_activity_at, 6),
                    toDateTime64(lc.first_judged_at, 6),
                    toDateTime64(ifNull(first_status_at, toDateTime64(0, 6)), 6)
                ]
            ) as attempt_candidates
        ),
        null,
        arrayMin(attempt_candidates)
    ) as first_attempt_at,
    dateDiff('second', first_attempt_at, mastered_at) as time_to_mastery_seconds,
    -- Assessment Snapshot: the competency's assessments in this course, and how
    -- many of them core judged met or below rule for the learner. Rows without a
    -- course, and competencies with no assessments of their own in the course
    -- (a parent assessed only through its sub-competencies), have none.
    cc.assessments_total as assessments_total,
    lc.assessments_met as assessments_met,
    lc.assessments_below as assessments_below,
    users.name as name,
    users.username as username,
    users.email as email
from learner_rows as lr
inner join competencies as c on c.tag_id = lr.tag_id
left join
    first_activity as fa
    on fa.actor_id = lr.actor_id
    and fa.tag_id = lr.tag_id
    and fa.course_key = lr.course_key
left join
    criteria_counts as cc on cc.tag_id = lr.tag_id and cc.course_key = lr.course_key
left join
    learner_criteria as lc
    on lc.actor_id = lr.actor_id
    and lc.tag_id = lr.tag_id
    and lc.course_key = lr.course_key
left join
    {{ ASPECTS_EVENT_SINK_DATABASE }}.dim_course_names as names
    on names.course_key = lr.course_key
left join
    {{ DBT_PROFILE_TARGET_DATABASE }}.dim_user_pii as users
    on lr.actor_id = toString(users.external_user_id)
