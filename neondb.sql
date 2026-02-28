--
-- PostgreSQL database dump
--

\restrict 7aFs54F46O2qM11n8D24ox0mRXibpVnBHJ0rZ0sKTE9Czmb6w134tqyhDDnQthp

-- Dumped from database version 18.1
-- Dumped by pg_dump version 18.1

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: activity_action; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.activity_action AS ENUM (
    'STARTED',
    'COMPLETED',
    'COMMENTED',
    'ACKNOWLEDGED',
    'SKIPPED',
    'ESCALATED'
);


ALTER TYPE public.activity_action OWNER TO postgres;

--
-- Name: checklist_item_type; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.checklist_item_type AS ENUM (
    'ROUTINE',
    'TIMED',
    'SCHEDULED_EVENT',
    'CONDITIONAL',
    'INFORMATIONAL'
);


ALTER TYPE public.checklist_item_type OWNER TO postgres;

--
-- Name: checklist_status; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.checklist_status AS ENUM (
    'OPEN',
    'IN_PROGRESS',
    'PENDING_REVIEW',
    'COMPLETED',
    'COMPLETED_WITH_EXCEPTIONS',
    'INCOMPLETE'
);


ALTER TYPE public.checklist_status OWNER TO postgres;

--
-- Name: item_status; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.item_status AS ENUM (
    'PENDING',
    'IN_PROGRESS',
    'COMPLETED',
    'SKIPPED',
    'FAILED'
);


ALTER TYPE public.item_status OWNER TO postgres;

--
-- Name: score_reason; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.score_reason AS ENUM (
    'ON_TIME_COMPLETION',
    'EARLY_COMPLETION',
    'PERFECT_SHIFT',
    'TEAM_COLLABORATION',
    'QUICK_RESOLUTION',
    'ESCALATION_HANDLED',
    'EXCEPTION_PREVENTED'
);


ALTER TYPE public.score_reason OWNER TO postgres;

--
-- Name: shift_type; Type: TYPE; Schema: public; Owner: postgres
--

CREATE TYPE public.shift_type AS ENUM (
    'MORNING',
    'AFTERNOON',
    'NIGHT'
);


ALTER TYPE public.shift_type OWNER TO postgres;

--
-- Name: award_completion_points(uuid, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.award_completion_points(p_instance_id uuid, p_user_id uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_shift_type shift_type;
    v_completion_time TIMESTAMPTZ;
    v_shift_end TIMESTAMPTZ;
    v_perfect_shift BOOLEAN;
    v_points INTEGER := 0;
BEGIN
    -- Get shift details
    SELECT shift, shift_end INTO v_shift_type, v_shift_end
    FROM checklist_instances
    WHERE id = p_instance_id;
    
    -- Get completion time
    SELECT MAX(completed_at) INTO v_completion_time
    FROM checklist_instance_items
    WHERE instance_id = p_instance_id AND status = 'COMPLETED';
    
    -- Check if perfect shift (no skips/failures)
    SELECT NOT EXISTS (
        SELECT 1 FROM checklist_instance_items 
        WHERE instance_id = p_instance_id 
        AND status IN ('SKIPPED', 'FAILED')
    ) INTO v_perfect_shift;
    
    -- Calculate points
    IF v_perfect_shift THEN
        v_points := v_points + 50; -- Perfect shift bonus
        INSERT INTO gamification_scores (user_id, shift_instance_id, points, reason)
        VALUES (p_user_id, p_instance_id, 50, 'PERFECT_SHIFT');
    END IF;
    
    -- Early completion bonus
    IF v_completion_time < v_shift_end THEN
        v_points := v_points + 20;
        INSERT INTO gamification_scores (user_id, shift_instance_id, points, reason)
        VALUES (p_user_id, p_instance_id, 20, 'EARLY_COMPLETION');
    ELSE
        v_points := v_points + 10; -- On-time completion
        INSERT INTO gamification_scores (user_id, shift_instance_id, points, reason)
        VALUES (p_user_id, p_instance_id, 10, 'ON_TIME_COMPLETION');
    END IF;
    
    -- Update user streak
    PERFORM update_user_streak(p_user_id, p_instance_id, v_perfect_shift);
    
END;
$$;


ALTER FUNCTION public.award_completion_points(p_instance_id uuid, p_user_id uuid) OWNER TO postgres;

--
-- Name: check_and_update_checklist_completion(uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.check_and_update_checklist_completion(p_instance_id uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_total_items INTEGER;
    v_completed_items INTEGER;
    v_required_items INTEGER;
    v_completed_required INTEGER;
    v_current_status checklist_status;
BEGIN
    -- Get counts
    SELECT 
        COUNT(*),
        COUNT(CASE WHEN cii.status = 'COMPLETED' THEN 1 END),
        COUNT(CASE WHEN cti.is_required = TRUE THEN 1 END),
        COUNT(CASE WHEN cti.is_required = TRUE AND cii.status = 'COMPLETED' THEN 1 END),
        ci.status
    INTO 
        v_total_items,
        v_completed_items,
        v_required_items,
        v_completed_required,
        v_current_status
    FROM checklist_instances ci
    JOIN checklist_instance_items cii ON ci.id = cii.instance_id
    JOIN checklist_template_items cti ON cii.template_item_id = cti.id
    WHERE ci.id = p_instance_id
    GROUP BY ci.id, ci.status;
    
    -- Update checklist status based on completion
    IF v_required_items > 0 AND v_completed_required = v_required_items THEN
        -- All required items completed
        IF v_current_status != 'PENDING_REVIEW' AND v_current_status != 'COMPLETED' THEN
            PERFORM update_checklist_instance_status(
                p_instance_id,
                'PENDING_REVIEW',
                (SELECT completed_by FROM checklist_instance_items 
                 WHERE instance_id = p_instance_id AND status = 'COMPLETED' 
                 ORDER BY completed_at DESC LIMIT 1)
            );
        END IF;
    ELSIF v_current_status = 'IN_PROGRESS' AND v_completed_items = v_total_items THEN
        -- All items completed (including optional)
        PERFORM update_checklist_instance_status(
            p_instance_id,
            'PENDING_REVIEW',
            (SELECT completed_by FROM checklist_instance_items 
             WHERE instance_id = p_instance_id AND status = 'COMPLETED' 
             ORDER BY completed_at DESC LIMIT 1)
        );
    END IF;
END;
$$;


ALTER FUNCTION public.check_and_update_checklist_completion(p_instance_id uuid) OWNER TO postgres;

--
-- Name: copy_template_subitems_to_instance(uuid, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.copy_template_subitems_to_instance(p_instance_item_id uuid, p_template_item_id uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- Copy subitems from template to instance
    INSERT INTO checklist_instance_subitems (
        instance_item_id,
        title,
        description,
        item_type,
        is_required,
        status,
        severity,
        sort_order
    )
    SELECT
        p_instance_item_id,
        cts.title,
        cts.description,
        cts.item_type,
        cts.is_required,
        'PENDING',
        cts.severity,
        cts.sort_order
    FROM checklist_template_subitems cts
    WHERE cts.template_item_id = p_template_item_id
    ORDER BY cts.sort_order;
END;
$$;


ALTER FUNCTION public.copy_template_subitems_to_instance(p_instance_item_id uuid, p_template_item_id uuid) OWNER TO postgres;

--
-- Name: escalate_checklist_item(uuid, uuid, text, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.escalate_checklist_item(p_item_id uuid, p_user_id uuid, p_comment text, p_escalation_level integer DEFAULT 1) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_escalation_id UUID;
    v_instance_id UUID;
BEGIN
    -- Get instance ID
    SELECT instance_id INTO v_instance_id
    FROM checklist_instance_items
    WHERE id = p_item_id;
    
    -- Update item status to failed (escalated)
    PERFORM update_checklist_item_status(
        p_item_id,
        'FAILED',
        p_user_id,
        p_comment,
        'ESCALATED_TO_LEVEL_' || p_escalation_level
    );
    
    -- Create escalation record
    INSERT INTO checklist_overrides (
        instance_id,
        supervisor_id,
        reason
    ) VALUES (
        v_instance_id,
        p_user_id,
        'Item escalated: ' || p_comment
    )
    RETURNING id INTO v_escalation_id;
    
    -- Award escalation points
    INSERT INTO gamification_scores (user_id, shift_instance_id, points, reason)
    VALUES (p_user_id, v_instance_id, 15, 'ESCALATION_HANDLED');
    
    RETURN v_escalation_id;
END;
$$;


ALTER FUNCTION public.escalate_checklist_item(p_item_id uuid, p_user_id uuid, p_comment text, p_escalation_level integer) OWNER TO postgres;

--
-- Name: generate_handover_report(uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.generate_handover_report(p_instance_id uuid) RETURNS jsonb
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_report JSONB;
BEGIN
    SELECT jsonb_build_object(
        'shift_info', jsonb_build_object(
            'shift_id', ci.id,
            'shift_type', ci.shift,
            'date', ci.checklist_date,
            'status', ci.status,
            'start_time', ci.shift_start,
            'end_time', ci.shift_end,
            'completed_by', u.username
        ),
        'completion_stats', jsonb_build_object(
            'total_items', COUNT(cii.id),
            'completed_items', COUNT(CASE WHEN cii.status = 'COMPLETED' THEN 1 END),
            'skipped_items', COUNT(CASE WHEN cii.status = 'SKIPPED' THEN 1 END),
            'failed_items', COUNT(CASE WHEN cii.status = 'FAILED' THEN 1 END),
            'completion_rate', ROUND(
                COUNT(CASE WHEN cii.status = 'COMPLETED' THEN 1 END)::DECIMAL / 
                GREATEST(COUNT(*), 1) * 100, 2
            )
        ),
        'pending_issues', (
            SELECT jsonb_agg(jsonb_build_object(
                'item_title', cti.title,
                'status', cii.status,
                'reason', COALESCE(cii.failure_reason, cii.skipped_reason),
                'last_activity', (
                    SELECT cia.created_at
                    FROM checklist_item_activity cia
                    WHERE cia.instance_item_id = cii.id
                    ORDER BY cia.created_at DESC
                    LIMIT 1
                )
            ))
            FROM checklist_instance_items cii
            JOIN checklist_template_items cti ON cii.template_item_id = cti.id
            WHERE cii.instance_id = p_instance_id
              AND cii.status IN ('FAILED', 'SKIPPED')
        ),
        'handover_notes', (
            SELECT jsonb_agg(jsonb_build_object(
                'content', hn.content,
                'priority', hn.priority,
                'created_at', hn.created_at,
                'created_by', creator.username
            ))
            FROM handover_notes hn
            JOIN users creator ON hn.created_by = creator.id
            WHERE hn.from_instance_id = p_instance_id
        ),
        'team_performance', (
            SELECT jsonb_agg(jsonb_build_object(
                'user', p.username,
                'items_completed', COUNT(cii.id),
                'points_earned', COALESCE(SUM(gs.points), 0)
            ))
            FROM checklist_participants cp
            JOIN users p ON cp.user_id = p.id
            LEFT JOIN checklist_instance_items cii ON cii.instance_id = cp.instance_id 
                AND cii.completed_by = cp.user_id
                AND cii.status = 'COMPLETED'
            LEFT JOIN gamification_scores gs ON gs.user_id = cp.user_id 
                AND gs.shift_instance_id = p_instance_id
            WHERE cp.instance_id = p_instance_id
            GROUP BY p.id, p.username
        )
    ) INTO v_report
    FROM checklist_instances ci
    LEFT JOIN users u ON ci.closed_by = u.id
    LEFT JOIN checklist_instance_items cii ON ci.id = cii.instance_id
    WHERE ci.id = p_instance_id
    GROUP BY ci.id, u.username;
    
    RETURN v_report;
END;
$$;


ALTER FUNCTION public.generate_handover_report(p_instance_id uuid) OWNER TO postgres;

--
-- Name: get_checklist_completion_with_subitems(uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.get_checklist_completion_with_subitems(p_instance_id uuid) RETURNS numeric
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_total_actionable INTEGER;
    v_completed INTEGER;
    v_completion_percent NUMERIC;
BEGIN
    SELECT 
        -- Total actionable (items + subitems)
        COUNT(cii.id) +
        COALESCE((
            SELECT COUNT(*)
            FROM checklist_instance_subitems cis
            WHERE cis.instance_item_id IN (
                SELECT id 
                FROM checklist_instance_items
                WHERE instance_id = p_instance_id
            )
        ), 0),

        -- Total completed
        COUNT(CASE WHEN cii.status = 'COMPLETED' THEN 1 END) +
        COALESCE((
            SELECT COUNT(*)
            FROM checklist_instance_subitems cis
            WHERE cis.instance_item_id IN (
                SELECT id 
                FROM checklist_instance_items
                WHERE instance_id = p_instance_id
            )
            AND cis.status = 'COMPLETED'
        ), 0)

    INTO v_total_actionable, v_completed
    FROM checklist_instance_items cii
    WHERE cii.instance_id = p_instance_id;

    IF v_total_actionable = 0 THEN
        v_completion_percent := 0;
    ELSE
        v_completion_percent :=
            ROUND((v_completed::NUMERIC / v_total_actionable::NUMERIC) * 100, 2);
    END IF;

    RETURN v_completion_percent;
END;
$$;


ALTER FUNCTION public.get_checklist_completion_with_subitems(p_instance_id uuid) OWNER TO postgres;

--
-- Name: get_shift_performance_metrics(date, date); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.get_shift_performance_metrics(p_start_date date DEFAULT (CURRENT_DATE - '30 days'::interval), p_end_date date DEFAULT CURRENT_DATE) RETURNS TABLE(shift_date date, shift_type public.shift_type, total_instances integer, completed_on_time integer, completed_with_exceptions integer, avg_completion_time interval, avg_points_per_shift numeric)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT 
        ci.checklist_date,
        ci.shift,
        COUNT(*) as total_instances,
        COUNT(CASE WHEN ci.status = 'COMPLETED' AND ci.closed_at <= ci.shift_end THEN 1 END) as completed_on_time,
        COUNT(CASE WHEN ci.status IN ('COMPLETED_WITH_EXCEPTIONS', 'CLOSED_BY_EXCEPTION') THEN 1 END) as completed_with_exceptions,
        AVG(ci.closed_at - ci.shift_start) FILTER (WHERE ci.closed_at IS NOT NULL) as avg_completion_time,
        COALESCE(AVG(gs.total_points), 0) as avg_points_per_shift
    FROM checklist_instances ci
    LEFT JOIN (
        SELECT shift_instance_id, SUM(points) as total_points
        FROM gamification_scores
        GROUP BY shift_instance_id
    ) gs ON ci.id = gs.shift_instance_id
    WHERE ci.checklist_date BETWEEN p_start_date AND p_end_date
    GROUP BY ci.checklist_date, ci.shift
    ORDER BY ci.checklist_date DESC, ci.shift;
END;
$$;


ALTER FUNCTION public.get_shift_performance_metrics(p_start_date date, p_end_date date) OWNER TO postgres;

--
-- Name: get_system_health_status(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.get_system_health_status() RETURNS TABLE(metric_name text, metric_value text, status text, last_updated timestamp with time zone)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    -- Active checklists
    SELECT 
        'Active Checklists',
        COUNT(*)::TEXT,
        CASE WHEN COUNT(*) > 0 THEN 'HEALTHY' ELSE 'IDLE' END,
        now()
    FROM checklist_instances
    WHERE status IN ('OPEN', 'IN_PROGRESS', 'PENDING_REVIEW')
    
    UNION ALL
    
    -- Pending escalations
    SELECT 
        'Pending Escalations',
        COUNT(*)::TEXT,
        CASE WHEN COUNT(*) = 0 THEN 'HEALTHY' WHEN COUNT(*) <= 3 THEN 'WARNING' ELSE 'CRITICAL' END,
        now()
    FROM checklist_instance_items
    WHERE status = 'FAILED'
    
    UNION ALL
    
    -- Overdue checklists
    SELECT 
        'Overdue Checklists',
        COUNT(*)::TEXT,
        CASE WHEN COUNT(*) = 0 THEN 'HEALTHY' WHEN COUNT(*) <= 2 THEN 'WARNING' ELSE 'CRITICAL' END,
        now()
    FROM checklist_instances
    WHERE status IN ('OPEN', 'IN_PROGRESS')
      AND shift_end < now()
    
    UNION ALL
    
    -- Unread critical notifications
    SELECT 
        'Unread Critical Notifs',
        COUNT(*)::TEXT,
        CASE WHEN COUNT(*) = 0 THEN 'HEALTHY' ELSE 'ATTENTION_NEEDED' END,
        now()
    FROM notifications
    WHERE is_read = FALSE
      AND title LIKE '%CRITICAL%'
    
    UNION ALL
    
    -- System uptime
    SELECT 
        'Database Uptime',
        (EXTRACT(EPOCH FROM (now() - pg_postmaster_start_time())) / 3600)::INTEGER || ' hours',
        'HEALTHY',
        now()
    FROM pg_postmaster_start_time();
END;
$$;


ALTER FUNCTION public.get_system_health_status() OWNER TO postgres;

--
-- Name: process_scheduled_events(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.process_scheduled_events() RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_event RECORD;
    v_current_time TIMESTAMPTZ := now();
    v_notification_time TIMESTAMPTZ;
BEGIN
    FOR v_event IN 
        SELECT 
            cse.*,
            cti.title,
            ct.shift
        FROM checklist_scheduled_events cse
        JOIN checklist_template_items cti ON cse.template_item_id = cti.id
        JOIN checklist_templates ct ON cti.template_id = ct.id
        WHERE cse.event_datetime BETWEEN (v_current_time - INTERVAL '5 minutes') 
                                    AND (v_current_time + INTERVAL '5 minutes')
    LOOP
        -- Calculate notification time
        v_notification_time := v_event.event_datetime - 
                              (v_event.notify_before_minutes || ' minutes')::INTERVAL;
        
        -- Create notifications
        IF v_notification_time <= v_current_time THEN
            IF v_event.notify_all THEN
                -- Notify all users
                INSERT INTO notifications (user_id, title, message, related_entity, related_id)
                SELECT 
                    u.id,
                    'Scheduled Event: ' || v_event.title,
                    'Event scheduled for ' || v_event.event_datetime || ' is approaching',
                    'SCHEDULED_EVENT',
                    v_event.id
                FROM users u
                WHERE u.is_active = TRUE;
            ELSE
                -- Notify specific roles
                INSERT INTO notifications (role_id, title, message, related_entity, related_id)
                SELECT 
                    unnest(v_event.notify_roles),
                    'Scheduled Event: ' || v_event.title,
                    'Event scheduled for ' || v_event.event_datetime || ' is approaching',
                    'SCHEDULED_EVENT',
                    v_event.id;
            END IF;
            
            -- Log event
            INSERT INTO ops_events (
                event_type,
                entity_type,
                entity_id,
                payload
            ) VALUES (
                'SCHEDULED_EVENT_TRIGGERED',
                'SCHEDULED_EVENT',
                v_event.id,
                jsonb_build_object(
                    'event_time', v_event.event_datetime,
                    'title', v_event.title,
                    'shift', v_event.shift
                )
            );
        END IF;
    END LOOP;
END;
$$;


ALTER FUNCTION public.process_scheduled_events() OWNER TO postgres;

--
-- Name: update_checklist_instance_status(uuid, public.checklist_status, uuid, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.update_checklist_instance_status(p_instance_id uuid, p_new_status public.checklist_status, p_user_id uuid, p_comment text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_current_status checklist_status;
    v_requires_comment BOOLEAN;
BEGIN
    -- Get current status
    SELECT status INTO v_current_status
    FROM checklist_instances
    WHERE id = p_instance_id
    FOR UPDATE;
    
    -- Validate transition
    PERFORM validate_state_transition(
        'CHECKLIST_INSTANCE',
        v_current_status::TEXT,
        p_new_status::TEXT,
        p_user_id
    );
    
    -- Check if comment is required
    SELECT requires_comment INTO v_requires_comment
    FROM state_transition_rules
    WHERE entity_type = 'CHECKLIST_INSTANCE'
      AND from_status = v_current_status::TEXT
      AND to_status = p_new_status::TEXT;
    
    IF v_requires_comment AND (p_comment IS NULL OR p_comment = '') THEN
        RAISE EXCEPTION 'Comment is required for this status transition';
    END IF;
    
    -- Update status
    UPDATE checklist_instances
    SET status = p_new_status,
        closed_by = CASE WHEN p_new_status IN ('COMPLETED', 'COMPLETED_WITH_EXCEPTIONS', 'CLOSED_BY_EXCEPTION')
                         THEN p_user_id ELSE closed_by END,
        closed_at = CASE WHEN p_new_status IN ('COMPLETED', 'COMPLETED_WITH_EXCEPTIONS', 'CLOSED_BY_EXCEPTION')
                         THEN now() ELSE closed_at END
    WHERE id = p_instance_id;
    
    -- Log the activity
    INSERT INTO ops_events (
        event_type,
        entity_type,
        entity_id,
        payload
    ) VALUES (
        'CHECKLIST_STATUS_CHANGE',
        'CHECKLIST_INSTANCE',
        p_instance_id,
        jsonb_build_object(
            'from_status', v_current_status,
            'to_status', p_new_status,
            'user_id', p_user_id,
            'comment', p_comment,
            'timestamp', now()
        )
    );
    
    -- Award points for completion
    IF p_new_status = 'COMPLETED' THEN
        PERFORM award_completion_points(p_instance_id, p_user_id);
    END IF;
END;
$$;


ALTER FUNCTION public.update_checklist_instance_status(p_instance_id uuid, p_new_status public.checklist_status, p_user_id uuid, p_comment text) OWNER TO postgres;

--
-- Name: update_checklist_item_status(uuid, public.item_status, uuid, text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.update_checklist_item_status(p_item_id uuid, p_new_status public.item_status, p_user_id uuid, p_comment text DEFAULT NULL::text, p_reason text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_current_status item_status;
    v_instance_id UUID;
    v_requires_comment BOOLEAN;
BEGIN
    -- Get current status with lock
    SELECT status, instance_id INTO v_current_status, v_instance_id
    FROM checklist_instance_items
    WHERE id = p_item_id
    FOR UPDATE;
    
    -- Validate transition
    PERFORM validate_state_transition(
        'CHECKLIST_ITEM',
        v_current_status::TEXT,
        p_new_status::TEXT,
        p_user_id
    );
    
    -- Check if comment is required
    SELECT requires_comment INTO v_requires_comment
    FROM state_transition_rules
    WHERE entity_type = 'CHECKLIST_ITEM'
      AND from_status = v_current_status::TEXT
      AND to_status = p_new_status::TEXT;
    
    IF v_requires_comment AND (p_comment IS NULL OR p_comment = '') THEN
        RAISE EXCEPTION 'Comment is required for this status transition';
    END IF;
    
    -- Update item
    UPDATE checklist_instance_items
    SET status = p_new_status,
        completed_by = CASE WHEN p_new_status = 'COMPLETED' THEN p_user_id ELSE completed_by END,
        completed_at = CASE WHEN p_new_status = 'COMPLETED' THEN now() ELSE completed_at END,
        skipped_reason = CASE WHEN p_new_status = 'SKIPPED' THEN p_reason ELSE skipped_reason END,
        failure_reason = CASE WHEN p_new_status = 'FAILED' THEN p_reason ELSE failure_reason END
    WHERE id = p_item_id;
    
    -- Log activity
    INSERT INTO checklist_item_activity (
        instance_item_id,
        user_id,
        action,
        comment
    ) VALUES (
        p_item_id,
        p_user_id,
        CASE p_new_status
            WHEN 'IN_PROGRESS' THEN 'STARTED'
            WHEN 'COMPLETED' THEN 'COMPLETED'
            WHEN 'SKIPPED' THEN 'SKIPPED'
            WHEN 'FAILED' THEN 'ESCALATED'
            ELSE 'COMMENTED'
        END,
        p_comment
    );
    
    -- Log ops event
    INSERT INTO ops_events (
        event_type,
        entity_type,
        entity_id,
        payload
    ) VALUES (
        'ITEM_STATUS_CHANGE',
        'CHECKLIST_ITEM',
        p_item_id,
        jsonb_build_object(
            'from_status', v_current_status,
            'to_status', p_new_status,
            'user_id', p_user_id,
            'instance_id', v_instance_id,
            'comment', p_comment,
            'reason', p_reason
        )
    );
    
    -- Auto-promote checklist to IN_PROGRESS if first item started
    IF v_current_status = 'PENDING' AND p_new_status = 'IN_PROGRESS' THEN
        UPDATE checklist_instances
        SET status = 'IN_PROGRESS'
        WHERE id = v_instance_id AND status = 'OPEN';
    END IF;
    
    -- Check if all required items are completed
    PERFORM check_and_update_checklist_completion(v_instance_id);
END;
$$;


ALTER FUNCTION public.update_checklist_item_status(p_item_id uuid, p_new_status public.item_status, p_user_id uuid, p_comment text, p_reason text) OWNER TO postgres;

--
-- Name: update_user_streak(uuid, uuid, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.update_user_streak(p_user_id uuid, p_instance_id uuid, p_perfect_shift boolean) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_last_shift_date DATE;
    v_current_date DATE;
    v_current_streak INTEGER;
    v_longest_streak INTEGER;
    v_perfect_shifts INTEGER;
BEGIN
    SELECT checklist_date INTO v_current_date
    FROM checklist_instances
    WHERE id = p_instance_id;
    
    -- Get current streak
    SELECT current_streak_days, longest_streak_days, perfect_shifts_count, last_shift_date
    INTO v_current_streak, v_longest_streak, v_perfect_shifts, v_last_shift_date
    FROM user_operational_streaks
    WHERE user_id = p_user_id;
    
    -- Initialize if not exists
    IF v_current_streak IS NULL THEN
        INSERT INTO user_operational_streaks (
            user_id, current_streak_days, longest_streak_days, perfect_shifts_count, last_shift_date
        ) VALUES (
            p_user_id, 1, 1, 
            CASE WHEN p_perfect_shift THEN 1 ELSE 0 END,
            v_current_date
        );
        RETURN;
    END IF;
    
    -- Check if consecutive day
    IF v_last_shift_date = v_current_date - INTERVAL '1 day' THEN
        v_current_streak := v_current_streak + 1;
    ELSE
        v_current_streak := 1;
    END IF;
    
    -- Update longest streak
    IF v_current_streak > v_longest_streak THEN
        v_longest_streak := v_current_streak;
    END IF;
    
    -- Update perfect shifts
    IF p_perfect_shift THEN
        v_perfect_shifts := v_perfect_shifts + 1;
    END IF;
    
    -- Update record
    UPDATE user_operational_streaks
    SET 
        current_streak_days = v_current_streak,
        longest_streak_days = v_longest_streak,
        perfect_shifts_count = v_perfect_shifts,
        last_shift_date = v_current_date,
        updated_at = now()
    WHERE user_id = p_user_id;
    
END;
$$;


ALTER FUNCTION public.update_user_streak(p_user_id uuid, p_instance_id uuid, p_perfect_shift boolean) OWNER TO postgres;

--
-- Name: validate_state_transition(text, text, text, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.validate_state_transition(p_entity_type text, p_from_status text, p_to_status text, p_user_id uuid) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_rule state_transition_rules%ROWTYPE;
    v_user_roles UUID[];
BEGIN
    -- Get transition rule
    SELECT * INTO v_rule
    FROM state_transition_rules
    WHERE entity_type = p_entity_type
      AND from_status = p_from_status
      AND to_status = p_to_status;
    
    IF v_rule.id IS NULL THEN
        RAISE EXCEPTION 'Transition from % to % is not allowed for %', 
            p_from_status, p_to_status, p_entity_type;
    END IF;
    
    -- Check role permissions if specified
    IF v_rule.allowed_roles IS NOT NULL AND array_length(v_rule.allowed_roles, 1) > 0 THEN
        -- Get user roles
        SELECT array_agg(role_id) INTO v_user_roles
        FROM user_roles
        WHERE user_id = p_user_id;
        
        -- Check if user has any allowed role
        IF NOT (v_user_roles && v_rule.allowed_roles) THEN
            RAISE EXCEPTION 'User lacks required role for this transition';
        END IF;
    END IF;
    
    RETURN TRUE;
END;
$$;


ALTER FUNCTION public.validate_state_transition(p_entity_type text, p_from_status text, p_to_status text, p_user_id uuid) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: auth_events; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.auth_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    event_type character varying(50) NOT NULL,
    event_time timestamp with time zone DEFAULT now() NOT NULL,
    ip_address inet,
    metadata jsonb,
    user_agent text
);


ALTER TABLE public.auth_events OWNER TO postgres;

--
-- Name: auth_sessions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.auth_sessions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    issued_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone,
    ip_address inet,
    user_agent text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.auth_sessions OWNER TO postgres;

--
-- Name: checklist_instance_items; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_instance_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    instance_id uuid NOT NULL,
    template_item_id uuid NOT NULL,
    status public.item_status DEFAULT 'PENDING'::public.item_status NOT NULL,
    completed_by uuid,
    completed_at timestamp with time zone,
    skipped_reason text,
    failure_reason text,
    template_item_key text
);


ALTER TABLE public.checklist_instance_items OWNER TO postgres;

--
-- Name: checklist_instance_subitems; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_instance_subitems (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    instance_item_id uuid NOT NULL,
    title text NOT NULL,
    description text,
    item_type public.checklist_item_type DEFAULT 'ROUTINE'::public.checklist_item_type NOT NULL,
    is_required boolean DEFAULT true NOT NULL,
    status public.item_status DEFAULT 'PENDING'::public.item_status NOT NULL,
    completed_by uuid,
    completed_at timestamp with time zone,
    skipped_reason text,
    failure_reason text,
    severity integer DEFAULT 1,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.checklist_instance_subitems OWNER TO postgres;

--
-- Name: checklist_instances; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_instances (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    template_id uuid NOT NULL,
    checklist_date date NOT NULL,
    shift public.shift_type NOT NULL,
    shift_start timestamp with time zone NOT NULL,
    shift_end timestamp with time zone NOT NULL,
    status public.checklist_status DEFAULT 'OPEN'::public.checklist_status NOT NULL,
    created_by uuid,
    closed_by uuid,
    closed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    metadata jsonb,
    completion_time_seconds integer,
    exception_count integer DEFAULT 0,
    section_id uuid
);


ALTER TABLE public.checklist_instances OWNER TO postgres;

--
-- Name: checklist_item_activity; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_item_activity (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    instance_item_id uuid NOT NULL,
    user_id uuid NOT NULL,
    action public.activity_action NOT NULL,
    comment text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.checklist_item_activity OWNER TO postgres;

--
-- Name: checklist_overrides; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_overrides (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    instance_id uuid NOT NULL,
    supervisor_id uuid NOT NULL,
    reason text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.checklist_overrides OWNER TO postgres;

--
-- Name: checklist_participants; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_participants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    instance_id uuid NOT NULL,
    user_id uuid NOT NULL,
    joined_at timestamp with time zone DEFAULT now() NOT NULL,
    participant_section_id uuid
);


ALTER TABLE public.checklist_participants OWNER TO postgres;

--
-- Name: checklist_scheduled_events; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_scheduled_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    template_item_id uuid NOT NULL,
    event_datetime timestamp with time zone NOT NULL,
    notify_before_minutes integer DEFAULT 30 NOT NULL,
    notify_roles uuid[],
    notify_all boolean DEFAULT false,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.checklist_scheduled_events OWNER TO postgres;

--
-- Name: checklist_template_items; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_template_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    template_id uuid NOT NULL,
    title text NOT NULL,
    description text,
    item_type public.checklist_item_type NOT NULL,
    is_required boolean DEFAULT true NOT NULL,
    scheduled_time time without time zone,
    notify_before_minutes integer,
    severity integer DEFAULT 1,
    sort_order integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    is_active boolean DEFAULT true NOT NULL
);


ALTER TABLE public.checklist_template_items OWNER TO postgres;

--
-- Name: checklist_template_subitems; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_template_subitems (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    template_item_id uuid NOT NULL,
    title text NOT NULL,
    description text,
    item_type public.checklist_item_type DEFAULT 'ROUTINE'::public.checklist_item_type NOT NULL,
    is_required boolean DEFAULT true NOT NULL,
    scheduled_time time without time zone,
    notify_before_minutes integer,
    severity integer DEFAULT 1,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.checklist_template_subitems OWNER TO postgres;

--
-- Name: checklist_templates; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.checklist_templates (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text,
    shift public.shift_type NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    version integer DEFAULT 1 NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    section_id uuid
);


ALTER TABLE public.checklist_templates OWNER TO postgres;

--
-- Name: department; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.department (
    id integer NOT NULL,
    department_name text NOT NULL
);


ALTER TABLE public.department OWNER TO postgres;

--
-- Name: department_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.department_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.department_id_seq OWNER TO postgres;

--
-- Name: department_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.department_id_seq OWNED BY public.department.id;


--
-- Name: department_sections; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.department_sections (
    department_id integer NOT NULL,
    section_id uuid NOT NULL
);


ALTER TABLE public.department_sections OWNER TO postgres;

--
-- Name: gamification_scores; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.gamification_scores (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    shift_instance_id uuid NOT NULL,
    points integer DEFAULT 0 NOT NULL,
    reason public.score_reason NOT NULL,
    metadata jsonb,
    awarded_by uuid,
    awarded_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.gamification_scores OWNER TO postgres;

--
-- Name: handover_notes; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.handover_notes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    from_instance_id uuid NOT NULL,
    to_instance_id uuid,
    content text NOT NULL,
    priority integer DEFAULT 1,
    acknowledged_by uuid,
    acknowledged_at timestamp with time zone,
    resolved_by uuid,
    resolved_at timestamp with time zone,
    resolution_notes text,
    created_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE public.handover_notes OWNER TO postgres;

--
-- Name: item_subitem_status; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.item_subitem_status AS
 SELECT cii.id AS item_id,
    cii.instance_id,
    count(cis.id) AS total_subitems,
    count(
        CASE
            WHEN (cis.status = 'COMPLETED'::public.item_status) THEN 1
            ELSE NULL::integer
        END) AS completed_subitems,
    count(
        CASE
            WHEN (cis.status = 'SKIPPED'::public.item_status) THEN 1
            ELSE NULL::integer
        END) AS skipped_subitems,
    count(
        CASE
            WHEN (cis.status = 'FAILED'::public.item_status) THEN 1
            ELSE NULL::integer
        END) AS failed_subitems,
    count(
        CASE
            WHEN (cis.status = ANY (ARRAY['PENDING'::public.item_status, 'IN_PROGRESS'::public.item_status])) THEN 1
            ELSE NULL::integer
        END) AS pending_subitems,
        CASE
            WHEN (count(cis.id) = 0) THEN NULL::text
            WHEN (count(cis.id) = count(
            CASE
                WHEN (cis.status = 'COMPLETED'::public.item_status) THEN 1
                ELSE NULL::integer
            END)) THEN 'COMPLETED'::text
            WHEN (count(cis.id) = count(
            CASE
                WHEN (cis.status = ANY (ARRAY['COMPLETED'::public.item_status, 'SKIPPED'::public.item_status])) THEN 1
                ELSE NULL::integer
            END)) THEN 'COMPLETED_WITH_EXCEPTIONS'::text
            WHEN (count(
            CASE
                WHEN (cis.status = ANY (ARRAY['COMPLETED'::public.item_status, 'SKIPPED'::public.item_status, 'FAILED'::public.item_status])) THEN 1
                ELSE NULL::integer
            END) > 0) THEN 'IN_PROGRESS'::text
            ELSE 'PENDING'::text
        END AS subitems_status
   FROM (public.checklist_instance_items cii
     LEFT JOIN public.checklist_instance_subitems cis ON ((cii.id = cis.instance_item_id)))
  WHERE (cis.id IS NOT NULL)
  GROUP BY cii.id, cii.instance_id;


ALTER VIEW public.item_subitem_status OWNER TO postgres;

--
-- Name: notifications; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.notifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    role_id uuid,
    title text NOT NULL,
    message text NOT NULL,
    related_entity text,
    related_id uuid,
    is_read boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.notifications OWNER TO postgres;

--
-- Name: ops_events; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.ops_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    event_type text NOT NULL,
    entity_type text NOT NULL,
    entity_id uuid NOT NULL,
    payload jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.ops_events OWNER TO postgres;

--
-- Name: permissions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.permissions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code character varying(100) NOT NULL,
    description text NOT NULL
);


ALTER TABLE public.permissions OWNER TO postgres;

--
-- Name: playing_with_neon; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.playing_with_neon (
    id integer NOT NULL,
    name text NOT NULL,
    value real
);


ALTER TABLE public.playing_with_neon OWNER TO postgres;

--
-- Name: playing_with_neon_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.playing_with_neon_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.playing_with_neon_id_seq OWNER TO postgres;

--
-- Name: playing_with_neon_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.playing_with_neon_id_seq OWNED BY public.playing_with_neon.id;


--
-- Name: role_permissions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.role_permissions (
    role_id uuid NOT NULL,
    permission_id uuid NOT NULL
);


ALTER TABLE public.role_permissions OWNER TO postgres;

--
-- Name: roles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name character varying(100) NOT NULL,
    description text,
    is_system boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.roles OWNER TO postgres;

--
-- Name: scheduled_shifts; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.scheduled_shifts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    shift_id integer,
    user_id uuid,
    date date NOT NULL,
    start_ts timestamp with time zone,
    end_ts timestamp with time zone,
    assigned_by uuid,
    status text DEFAULT 'ASSIGNED'::text,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT now(),
    pattern_id uuid,
    assignment_id uuid,
    from_bulk_assign boolean DEFAULT false
);


ALTER TABLE public.scheduled_shifts OWNER TO postgres;

--
-- Name: sections; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.sections (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    section_name text NOT NULL,
    manager_id uuid
);


ALTER TABLE public.sections OWNER TO postgres;

--
-- Name: shift_exceptions; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.shift_exceptions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    exception_date date NOT NULL,
    shift_id integer,
    is_day_off boolean DEFAULT false,
    reason text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE public.shift_exceptions OWNER TO postgres;

--
-- Name: shift_pattern_days; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.shift_pattern_days (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    pattern_id uuid NOT NULL,
    day_of_week integer NOT NULL,
    shift_id integer,
    is_off_day boolean DEFAULT false,
    metadata jsonb,
    CONSTRAINT shift_pattern_days_day_of_week_check CHECK (((day_of_week >= 0) AND (day_of_week <= 6)))
);


ALTER TABLE public.shift_pattern_days OWNER TO postgres;

--
-- Name: shift_patterns; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.shift_patterns (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text,
    section_id uuid NOT NULL,
    pattern_type text NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT shift_patterns_pattern_type_check CHECK ((pattern_type = ANY (ARRAY['FIXED'::text, 'ROTATING'::text, 'CUSTOM'::text])))
);


ALTER TABLE public.shift_patterns OWNER TO postgres;

--
-- Name: shifts; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.shifts (
    id integer NOT NULL,
    name text NOT NULL,
    start_time time without time zone NOT NULL,
    end_time time without time zone NOT NULL,
    timezone text DEFAULT 'UTC'::text,
    color text,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE public.shifts OWNER TO postgres;

--
-- Name: shifts_id_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

CREATE SEQUENCE public.shifts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.shifts_id_seq OWNER TO postgres;

--
-- Name: shifts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: postgres
--

ALTER SEQUENCE public.shifts_id_seq OWNED BY public.shifts.id;


--
-- Name: state_transition_rules; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.state_transition_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    entity_type text NOT NULL,
    from_status text NOT NULL,
    to_status text NOT NULL,
    allowed_roles uuid[],
    requires_comment boolean DEFAULT false,
    requires_approval boolean DEFAULT false,
    cooldown_seconds integer DEFAULT 0,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    allows_roles boolean
);


ALTER TABLE public.state_transition_rules OWNER TO postgres;

--
-- Name: user_days_off; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_days_off (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    start_date date NOT NULL,
    end_date date NOT NULL,
    reason text,
    status text DEFAULT 'PENDING'::text,
    approved_by uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT user_days_off_status_check CHECK ((status = ANY (ARRAY['PENDING'::text, 'APPROVED'::text, 'REJECTED'::text, 'CANCELLED'::text])))
);


ALTER TABLE public.user_days_off OWNER TO postgres;

--
-- Name: user_departments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_departments (
    user_id uuid NOT NULL,
    department_id integer NOT NULL
);


ALTER TABLE public.user_departments OWNER TO postgres;

--
-- Name: user_operational_streaks; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_operational_streaks (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    current_streak_days integer DEFAULT 0 NOT NULL,
    longest_streak_days integer DEFAULT 0 NOT NULL,
    perfect_shifts_count integer DEFAULT 0 NOT NULL,
    total_points integer DEFAULT 0 NOT NULL,
    shift_completion_rate numeric(5,2) DEFAULT 0.0,
    last_shift_date date,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.user_operational_streaks OWNER TO postgres;

--
-- Name: user_roles; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_roles (
    user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL,
    assigned_by uuid
);


ALTER TABLE public.user_roles OWNER TO postgres;

--
-- Name: user_shift_assignments; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.user_shift_assignments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    shift_pattern_id uuid,
    assigned_by uuid,
    start_date date NOT NULL,
    end_date date,
    notes text,
    status text DEFAULT 'ACTIVE'::text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT user_shift_assignments_status_check CHECK ((status = ANY (ARRAY['ACTIVE'::text, 'INACTIVE'::text, 'SUSPENDED'::text])))
);


ALTER TABLE public.user_shift_assignments OWNER TO postgres;

--
-- Name: users; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    username character varying(100) NOT NULL,
    email character varying(255),
    first_name character varying(255) NOT NULL,
    last_name character varying(255) NOT NULL,
    password_hash text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    is_locked boolean DEFAULT false NOT NULL,
    is_flagged boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    last_login_at timestamp with time zone,
    created_by uuid,
    section_id uuid,
    department_id integer
);


ALTER TABLE public.users OWNER TO postgres;

--
-- Name: v_active_checklists; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_active_checklists AS
SELECT
    NULL::uuid AS id,
    NULL::public.shift_type AS shift,
    NULL::date AS checklist_date,
    NULL::public.checklist_status AS status,
    NULL::bigint AS participant_count,
    NULL::bigint AS completed_items,
    NULL::bigint AS pending_items,
    NULL::bigint AS skipped_items,
    NULL::bigint AS failed_items;


ALTER VIEW public.v_active_checklists OWNER TO postgres;

--
-- Name: v_active_checklists_by_section; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_active_checklists_by_section AS
 SELECT ci.id,
    ci.template_id,
    ci.checklist_date,
    ci.shift,
    ci.status,
    ci.section_id,
    count(cp.user_id) FILTER (WHERE (cp.user_id IS NOT NULL)) AS participants_count
   FROM (public.checklist_instances ci
     LEFT JOIN public.checklist_participants cp ON ((cp.instance_id = ci.id)))
  GROUP BY ci.id, ci.template_id, ci.checklist_date, ci.shift, ci.status, ci.section_id;


ALTER VIEW public.v_active_checklists_by_section OWNER TO postgres;

--
-- Name: v_user_activity_summary; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_user_activity_summary AS
 SELECT u.id,
    u.username,
    u.email,
    count(DISTINCT ca.id) AS total_activities,
    count(DISTINCT
        CASE
            WHEN (ca.action = 'COMPLETED'::public.activity_action) THEN ca.id
            ELSE NULL::uuid
        END) AS completed_count,
    count(DISTINCT
        CASE
            WHEN (ca.action = 'SKIPPED'::public.activity_action) THEN ca.id
            ELSE NULL::uuid
        END) AS skipped_count,
    count(DISTINCT
        CASE
            WHEN (ca.action = 'ESCALATED'::public.activity_action) THEN ca.id
            ELSE NULL::uuid
        END) AS escalated_count,
    max(ca.created_at) AS last_activity
   FROM (public.users u
     LEFT JOIN public.checklist_item_activity ca ON ((u.id = ca.user_id)))
  GROUP BY u.id, u.username, u.email
  ORDER BY (count(DISTINCT ca.id)) DESC;


ALTER VIEW public.v_user_activity_summary OWNER TO postgres;

--
-- Name: v_user_schedule_view; Type: VIEW; Schema: public; Owner: postgres
--

CREATE VIEW public.v_user_schedule_view AS
 WITH user_assignments AS (
         SELECT usa.user_id,
            usa.shift_pattern_id,
            usa.start_date,
            COALESCE((usa.end_date)::timestamp without time zone, (CURRENT_DATE + '2 years'::interval)) AS end_date,
            usa.status
           FROM public.user_shift_assignments usa
          WHERE (usa.status = 'ACTIVE'::text)
        )
 SELECT DISTINCT u.id AS user_id,
    u.first_name,
    u.last_name,
    u.email,
    (generate_series((CURRENT_DATE)::timestamp without time zone, (CURRENT_DATE + '90 days'::interval), '1 day'::interval))::date AS scheduled_date,
    (EXTRACT(dow FROM generate_series((CURRENT_DATE)::timestamp without time zone, (CURRENT_DATE + '90 days'::interval), '1 day'::interval)))::integer AS day_of_week
   FROM (public.users u
     LEFT JOIN user_assignments ua ON ((u.id = ua.user_id)))
  WHERE (u.is_active = true);


ALTER VIEW public.v_user_schedule_view OWNER TO postgres;

--
-- Name: department id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.department ALTER COLUMN id SET DEFAULT nextval('public.department_id_seq'::regclass);


--
-- Name: playing_with_neon id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.playing_with_neon ALTER COLUMN id SET DEFAULT nextval('public.playing_with_neon_id_seq'::regclass);


--
-- Name: shifts id; Type: DEFAULT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shifts ALTER COLUMN id SET DEFAULT nextval('public.shifts_id_seq'::regclass);


--
-- Data for Name: auth_events; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.auth_events (id, user_id, event_type, event_time, ip_address, metadata, user_agent) FROM stdin;
d6e9cbcb-5409-4437-b09d-19810cd1cf82	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-21 09:37:55.029578+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
e768c71a-245a-40ec-94ce-a0bb6c34a95a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-21 09:38:19.097635+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
412f975c-7b0d-42f3-b6a1-8a798408df4e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 06:54:08.095105+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
d57cad79-000c-471c-b140-2643b683886d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 06:56:42.795895+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
68bd4f51-59ad-4fa6-bdad-be6744db5c77	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 06:59:03.057337+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
29c4721a-b2c7-42a6-b058-1535cec93991	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:12:52.731955+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
c6296f32-b80b-4da3-afcd-986b5f644631	\N	LOGIN_FAILURE	2026-01-22 07:14:29.809867+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "reason": "Authentication service unavailable"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
acdc6591-13b5-4b5f-87e2-599ec9b47059	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:29:24.87859+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
e9922a1d-9428-4fe8-9852-1e243bd7891b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:32:59.963944+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
09402333-6a69-48a4-92e5-a5b3f65476fd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:35:01.625891+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
183fc6b7-3fa5-4cac-b19a-7d4d66febec0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:54:11.922327+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
236686ef-78af-4e1a-b7c6-fc7ac3ea1bb7	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:56:24.023834+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
cfba8ab1-a6ce-4a20-9a1c-986a6131a503	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-22 07:56:45.680405+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
91db932f-b7ca-417a-921b-1511014fd521	\N	LOGIN_FAILURE	2026-01-23 11:36:05.581862+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "reason": "Authentication service unavailable"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
6dc28a39-3664-4dad-81a2-f1a7b12a42be	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-23 12:12:30.28237+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
e245e8f1-7ac0-43c6-a93b-036aee2c9825	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-23 12:27:14.025586+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
d0c75296-a01b-4afc-b23e-37b46e235e84	\N	LOGIN_FAILURE	2026-01-23 12:29:44.253315+02	127.0.0.1	{"code": "AUTH_INVALID_CREDENTIALS", "email": "adonisrabson10@gmail.com", "reason": "Invalid email or password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
89dab45b-eabb-4d99-ac2a-c15ea5c928c6	\N	LOGIN_FAILURE	2026-01-23 12:51:34.482515+02	127.0.0.1	{"code": "AUTH_INVALID_CREDENTIALS", "email": "adonisrabson10@gmail.com", "reason": "Invalid email or password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
de2f2364-1c99-4bd5-bf67-b13a0a028dcf	\N	LOGIN_FAILURE	2026-01-23 12:52:18.92554+02	127.0.0.1	{"code": "AUTH_SERVICE_UNAVAILABLE", "email": "ashumba@afcholdings.co.zw", "reason": "Authentication service temporarily unavailable"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
4555ac24-94fd-4306-82d6-3b39f045a512	\N	LOGIN_FAILURE	2026-01-23 14:39:14.122457+02	127.0.0.1	{"code": "AD_AUTH_FAILED", "email": "ashumba@afcholdings.co.zw", "reason": "Active Directory authentication failed"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
376fe302-c40f-467d-b5f1-1babec2e08b4	\N	LOGIN_FAILURE	2026-01-23 14:51:19.973829+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
3e3b68c7-3987-4ad7-a657-7b0fa176face	\N	LOGIN_FAILURE	2026-01-23 15:00:53.678032+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
4bec7a64-475f-4d75-ac16-bb5479b83ddf	\N	LOGIN_FAILURE	2026-01-23 15:05:21.701436+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
d0fc9acf-d87c-409f-8e20-71c1e6e694d9	\N	LOGIN_FAILURE	2026-01-23 15:17:42.602419+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
91d16e56-80ee-49ea-a566-8ea250d6e5d6	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-23 15:18:11.948452+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
08687102-aaaa-4445-8955-e88aa4588ab6	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-23 15:54:24.182132+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
65ec7f52-e014-4c38-8f0a-cf6ac80718e7	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-23 16:19:39.338169+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
7f839e98-3fde-4cff-919d-75a472296c78	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 12:10:04.624162+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
9bf88add-0a58-4b6d-84a1-44e9b362529a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 12:36:03.907101+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
05badb96-cd2f-48a0-b452-15ec945b2207	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 12:53:19.706711+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
0b02f9bc-1192-4245-9497-f34a38b66214	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 13:04:16.00277+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
3e226e68-8859-40e9-aa5b-609b7dbf0caa	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 13:44:13.287628+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
7652a070-3682-4c14-8058-49ad9effdf58	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 14:17:06.106276+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
8fcc56fb-8bf2-4292-b931-0ced485bc11e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 15:00:40.251454+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
dbd123e9-a836-4210-87d8-1e18506a1809	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 15:14:32.223572+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
5f03de7c-48ca-432f-b14f-3b1cb6ea45a0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 15:51:32.022754+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
25f005bd-ff66-4fb2-a9e5-645c2d6b8bce	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 17:09:28.431225+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
a53bba01-9afc-42f4-a867-31c9f171d760	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 18:26:00.61263+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
176647b1-7117-402a-aa60-e72ceb3fce92	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:05:58.838626+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
013e699c-cff8-4c49-a0a1-87df1bfc3a75	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:06:15.124921+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
4f08f4bc-7b0e-4602-8c07-0afdb3f92e6b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:09:37.55679+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
e6a1c494-118b-466d-91d3-386a64878440	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:10:24.118646+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
fc1a3928-4e4f-4d1a-9830-bb19542122b8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:15:36.952187+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
e54b0fc8-3b18-4cd2-af72-0068213c8015	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:26:06.640949+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
65c5b514-812b-4ab3-9bb1-52468ea15b27	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:32:16.52573+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
2df2c741-1f0e-480f-84a4-09b1efad138c	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:32:31.959839+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
2de58311-46d4-4a19-b38a-bac6b4dd5fa7	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:39:07.524308+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
dbfd9d60-e41c-49f8-ba44-23c6faaea5c9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 19:53:56.892202+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
500d6373-2892-4d1d-b8a6-711946cd045c	\N	LOGIN_FAILURE	2026-01-24 19:57:48.572096+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Auth-Test/1.0
45c259a6-ccb0-4a80-a3db-52378f5d23fb	\N	LOGIN_FAILURE	2026-01-24 19:58:48.73132+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Auth-Test/1.0
9ca69177-07fa-410c-b58d-cebb57c1f998	\N	LOGIN_FAILURE	2026-01-24 19:59:20.370759+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Auth-Test/1.0
e78f2a7c-5679-4dcd-8b8d-3c21c62ba895	\N	LOGIN_FAILURE	2026-01-24 20:00:17.289085+02	127.0.0.1	{"code": "INVALID_CREDENTIALS", "email": "ashumba@afcholdings.co.zw", "reason": "Invalid email or password"}	Auth-Test/1.0
febca9c7-3c95-49b3-8e9d-7b4868675d60	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 20:02:20.050318+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
d7ccb6be-35c5-4be9-a84f-a81f1fa577ce	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 20:07:11.700971+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
16483eec-e28c-42ea-883c-fb2d95dde172	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-01-24 20:09:41.503452+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
d03a16b9-b124-458e-8851-76ea2c19d00f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-06 21:56:55.467662+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
0a964202-d155-4dbc-90d7-819eeaa21e39	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-07 17:03:43.182045+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
11feb962-482d-4528-bed0-fd6efe358739	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-07 19:44:11.850772+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
98e8a55f-dbce-4a4c-85c4-72208c032ad9	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-07 23:54:31.122616+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
27cf5cba-473d-49b0-8122-183b9669d90a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-08 20:51:42.816601+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
676eb77a-00ce-4aa1-9fb5-87a1198cd983	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-09 10:06:36.692431+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
a6d889bf-68fe-4676-b4da-fcdfd9dec655	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-09 10:07:26.172839+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
ec031011-9584-4211-80cc-a6f031e00219	42578c5c-8c58-4fdb-a090-90f581fa6b7c	LOGIN_SUCCESS	2026-02-09 10:09:03.082936+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "source": "sentinel", "username": "jchirawo", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
f7eb4750-3052-4f66-a1eb-e863cf332923	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-10 11:51:36.174394+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
304f156b-8e1c-4add-9e79-20b26ce9571e	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-10 11:51:55.463831+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
a18a7278-a10c-4d6a-bc62-206d8aa64db5	\N	LOGIN_FAILURE	2026-02-10 12:04:26.595477+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "reason": "User account disabled", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
5200bbef-b3ea-4f37-88fb-bd18dc84894c	\N	LOGIN_FAILURE	2026-02-10 12:04:47.733804+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "reason": "User account disabled", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
2f930a93-e36d-430b-aadc-7866782c91f3	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-10 12:05:55.838371+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 OPR/126.0.0.0
5ceb4682-b357-40c4-a595-d6f51f3e435a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-11 07:21:14.323968+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
a6c24bd7-bf5c-45f6-ba8d-1646bb3d6fff	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-13 15:26:10.914704+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0
2d19fd7f-eac2-484b-a455-3f180dcc24dd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-14 02:58:02.978397+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36
4ddae05f-1933-4936-9594-60de650f9dce	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-15 01:41:56.728432+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36
4546fc74-4acf-4184-84c3-1fac67a7b543	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-16 11:02:38.531099+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
3eccda59-420b-412c-9f41-14623ab4756c	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-16 20:30:27.555841+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
b6ae8338-7da2-4b9e-a10b-c89225d783b2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-17 11:32:10.072849+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
7ad38651-90d1-483a-a6c7-f4c638f59464	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-17 19:02:46.820473+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
6bbcc38c-b204-4735-93e2-f3e3df89e5e1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-18 09:14:43.713039+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
e47cdcb9-41cc-49ba-a2f0-6cfa37c17656	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-18 14:29:12.748793+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
9f10ed39-4f6b-496e-be3d-b7507bcff10c	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-19 09:17:47.743241+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
b0c39f71-00a7-41da-a1eb-88d599de31ea	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-19 13:26:39.360991+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
31c85f3a-9991-4b6a-8b82-899bfff602d9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-19 13:42:47.852359+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
69b22808-71b1-46d3-b4e3-05a7dbf2af8f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-20 14:54:04.938956+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
67dd0907-0c16-40f0-b2e4-5a46a66f8dce	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-20 18:28:56.773116+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
5e651295-6fbd-4d30-a02e-5e6797277da1	bac306fe-425f-4579-9a5c-c88c69e7a0ce	LOGIN_SUCCESS	2026-02-21 15:42:17.218801+02	127.0.0.1	{"email": "klisimati@afcholdings.co.zw", "source": "sentinel", "username": "klisimati", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
44a5618a-69ee-4481-8918-b61f472f38c9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-21 15:43:08.511229+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
3707c6cd-dd18-400f-9538-95540e80f349	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-22 15:43:53.349442+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
4674e383-7888-4894-b5c5-184d731bfe99	\N	LOGIN_FAILURE	2026-02-22 16:19:29.928713+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
64e04d53-0bed-4ab4-8d06-d35822b5408a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	LOGIN_SUCCESS	2026-02-22 16:19:50.825076+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "source": "sentinel", "username": "jchirawo", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
3a03e6f7-fd23-451e-9c43-62cb6205667b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-22 17:29:37.820852+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
5697810c-3b9e-40cf-b91e-0ac3b72cfaf1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	LOGIN_SUCCESS	2026-02-22 17:49:32.59645+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "source": "sentinel", "username": "jchirawo", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
88b7bfd0-9159-47a1-b050-30f6172d5147	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-22 19:13:53.527709+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
413e596d-fd44-4f5d-a422-f069e21ffd06	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-22 21:41:41.250473+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
74542413-e273-4af1-9e5e-1f53a6c81b05	\N	LOGIN_FAILURE	2026-02-22 21:44:20.002537+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
22a5a02a-db13-48dc-a165-6591c8088cc1	\N	LOGIN_FAILURE	2026-02-22 21:44:25.954676+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
fcbde2b3-c807-4097-b9f5-839464d91f13	\N	LOGIN_FAILURE	2026-02-22 21:44:59.956558+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
81713003-1914-49db-9cef-3970646901dc	\N	LOGIN_FAILURE	2026-02-22 21:45:38.804493+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
19596815-4b7b-4248-b676-86ac28c2397d	\N	LOGIN_FAILURE	2026-02-22 21:45:43.583766+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
fda4955b-011f-49b1-98df-1a5f3889c9bf	\N	LOGIN_FAILURE	2026-02-22 21:45:53.146313+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
1577f17a-a90a-4e04-80a7-4381035acd08	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-22 21:46:00.243013+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
3fa9ec6e-7b42-4f7f-8877-1e23b7c8919e	\N	LOGIN_FAILURE	2026-02-22 21:47:24.669594+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "reason": "Invalid email or password", "source": "sentinel"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
9fd946b1-1b86-4eb2-94a9-435486282bd1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	LOGIN_SUCCESS	2026-02-22 21:48:29.414848+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "source": "sentinel", "username": "jchirawo", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
47ee1083-58a2-4946-871f-be104b323d68	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-23 21:30:04.079358+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
3a73ae99-d207-4465-82a5-0cb858ab5f92	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-23 21:52:28.966889+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
3f848ba8-0ad0-4a42-8d8e-904e8d98f4e2	42578c5c-8c58-4fdb-a090-90f581fa6b7c	LOGIN_SUCCESS	2026-02-23 21:52:38.290407+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "source": "sentinel", "username": "jchirawo", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
19b3eb9a-d826-46d7-a7e2-ac31dcca1bab	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-24 14:50:37.795627+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
46420872-fc08-4714-93f3-9ecf9dbb181d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-24 14:58:50.571456+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
9905b64c-4c37-4fb1-968d-7a7b91ffc398	42578c5c-8c58-4fdb-a090-90f581fa6b7c	LOGIN_SUCCESS	2026-02-24 21:53:12.014557+02	127.0.0.1	{"email": "jchirawo@afcholdings.co.zw", "source": "sentinel", "username": "jchirawo", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 OPR/127.0.0.0
8416bbb7-4cce-4dfe-b129-517920752ceb	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-25 10:49:17.012617+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
976aff19-2022-4033-9940-16a7a6b6fe20	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-25 15:03:29.767867+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
f3caa9b0-0d9f-43d4-a47f-172dcd15c5ac	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	LOGIN_SUCCESS	2026-02-26 07:50:26.677882+02	127.0.0.1	{"email": "zmalunga@afcholdings.co.zw", "source": "sentinel", "username": "zmalunga", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
1eeb3cee-a1be-48b9-8a30-b3a41e2e62bf	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-26 07:50:42.392218+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
df442c89-be6e-48f1-9d3f-7b32b37baf78	785cfda9-38c7-4b8d-844a-5c8c7672a12b	LOGIN_SUCCESS	2026-02-28 07:57:07.22316+02	127.0.0.1	{"email": "ashumba@afcholdings.co.zw", "source": "sentinel", "username": "ashumba", "login_type": "password"}	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36 Edg/145.0.0.0
\.


--
-- Data for Name: auth_sessions; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.auth_sessions (id, user_id, issued_at, expires_at, revoked_at, ip_address, user_agent, created_at) FROM stdin;
3ae21acc-34b0-4729-aa2a-5ce232c36632	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-21 08:22:12.91139+02	2026-01-21 08:52:12.749128+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-21 08:22:12.749128+02
73bc96a9-1a20-4409-853a-51e8bb821c3f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-21 08:22:30.169658+02	2026-01-21 08:52:30.005391+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-21 08:22:30.005391+02
9066f822-a4bb-497b-bbcf-b3a90a519a16	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-21 08:36:34.575338+02	2026-01-21 09:06:34.416361+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-21 08:36:34.416361+02
125bda67-f1f9-4efa-8db1-1fa0005657cc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-21 09:37:54.242979+02	2026-01-21 10:07:54.086002+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-21 09:37:54.086002+02
73599893-3785-49ea-8751-9dee5eaf9e39	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-21 09:38:18.327428+02	2026-01-21 10:08:18.170148+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-21 09:38:18.170148+02
3c0cad3b-179a-4eef-ab7a-f0f96059c21d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 06:54:07.316049+02	2026-01-22 07:24:07.184952+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 06:54:07.184952+02
4ff7c50d-c12d-4b2a-b8aa-68d9d6f479f4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 06:56:42.025324+02	2026-01-22 07:26:41.891721+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 06:56:41.891721+02
3e0488ef-84df-4d7a-ba68-968ec5c1bee3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 06:59:02.111453+02	2026-01-22 07:29:01.978578+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 06:59:01.978578+02
04367397-db64-4f8e-9bc1-d6d7c7632715	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:12:51.794333+02	2026-01-22 07:42:51.65699+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:12:51.65699+02
7a8ed28f-0e77-42a0-aead-b3bc6faedc84	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:29:24.000068+02	2026-01-22 07:59:23.860494+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:29:23.860494+02
d51f99d7-db56-4ca7-a79d-7e116a2e4adc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:32:59.045117+02	2026-01-22 08:02:58.9105+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:32:58.9105+02
5c05a154-8a98-4279-ac44-22dc5ed3229a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:35:00.664703+02	2026-01-22 08:05:00.528807+02	2026-01-22 07:54:08.339789+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:35:00.528807+02
c251f585-5352-4cad-83b3-167564f3a0f5	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:54:11.002468+02	2026-01-22 08:24:10.860843+02	2026-01-22 07:56:20.507447+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:54:10.860843+02
46523dd9-3965-4fc2-ba5e-924e234075cd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:56:23.103222+02	2026-01-22 08:26:22.961193+02	2026-01-22 07:56:42.199873+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:56:22.961193+02
4587bf0a-b335-4d34-95f3-de91a68d711a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-22 07:56:44.829699+02	2026-01-22 08:26:44.68009+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-22 07:56:44.68009+02
8b76e924-bccd-4ec0-9262-db54799b4467	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 12:12:29.42136+02	2026-01-23 10:42:29.300502+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-23 10:12:29.300502+02
c5a198ca-ecc7-4b9c-bb93-531e1ce8823a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 12:12:26.699387+02	2026-01-24 12:12:26.699387+02	2026-01-23 12:27:10.443691+02	\N	\N	2026-01-23 12:12:26.699387+02
903ef997-adb7-48eb-a8fd-3986d592a44d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 12:27:13.074707+02	2026-01-23 10:57:12.956645+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-23 10:27:12.956645+02
16e72a22-29fa-400a-9e30-3dba5d405cd2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 15:18:11.170314+02	2026-01-23 13:48:11.043971+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-23 13:18:11.043971+02
bac0b914-c0dd-42fb-9c6f-3a9ac2081a93	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 15:18:08.858189+02	2026-01-24 15:18:08.858189+02	2026-01-23 15:54:21.095608+02	\N	\N	2026-01-23 15:18:08.858189+02
772bd56f-44af-4455-9ed6-bb6a912e431f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 15:54:23.407381+02	2026-01-23 14:24:23.281975+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-23 13:54:23.281975+02
af29190e-ee8e-4240-b5f2-c1a621eee77f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 16:19:38.571057+02	2026-01-23 14:49:38.443745+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-23 14:19:38.443745+02
a5e418ad-0d1a-4ef9-ae0e-8f1bd75efacb	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-23 16:19:36.239466+02	2026-01-24 16:19:36.239466+02	2026-01-24 12:10:00.105373+02	\N	\N	2026-01-23 16:19:36.239466+02
ef4eb5bb-3dad-49d0-962b-d74363be097a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 12:10:03.484043+02	2026-01-24 10:40:04.159556+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 10:10:04.159556+02
7074a795-0ab1-483f-a6e5-8a4d2011703a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 12:36:02.967021+02	2026-01-24 11:06:03.671038+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 10:36:03.671038+02
b5d68b78-695c-4e40-9c30-c6fde3ee12a9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 12:35:59.548294+02	2026-01-25 12:35:59.548294+02	2026-01-24 12:53:13.267099+02	\N	\N	2026-01-24 12:35:59.548294+02
c08a3edd-df82-4307-aa54-d468ddbd1076	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 12:53:18.696737+02	2026-01-24 13:23:19.404668+02	2026-01-24 13:04:09.031703+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 12:53:19.404668+02
8dfc8c98-57a6-49e9-afef-0de941630343	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 13:04:14.030105+02	2026-01-24 13:34:14.740903+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 13:04:14.740903+02
b1428626-617a-4379-9f59-d0d42d173ece	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 13:44:12.327666+02	2026-01-24 14:14:13.073119+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 13:44:13.073119+02
4bb965e4-6f4b-4bb2-ac84-aa11eeed1f26	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 13:44:08.649949+02	2026-01-25 13:44:08.649949+02	2026-01-24 14:17:00.506014+02	\N	\N	2026-01-24 13:44:08.649949+02
a85c9e51-c2a5-4731-98cf-8e05bd5a07cb	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 14:17:04.905443+02	2026-01-24 14:47:05.625399+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 14:17:05.625399+02
d2016249-0016-4bdd-bba1-3d743ba40549	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 15:00:39.351573+02	2026-01-24 15:30:40.116626+02	2026-01-24 15:14:27.705523+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 15:00:40.116626+02
9daad6f6-5f3c-4bf8-83fe-776512adfd65	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 15:14:31.343652+02	2026-01-24 15:44:32.101536+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 15:14:32.101536+02
9234722a-bcc3-4044-ab34-61ef810d5edd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 15:00:35.733044+02	2026-01-25 15:00:35.733044+02	2026-01-24 15:51:27.381365+02	\N	\N	2026-01-24 15:00:35.733044+02
64b85193-7a3a-4903-b45a-b20f5865cad2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 15:51:31.062691+02	2026-01-24 16:21:31.855972+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 15:51:31.855972+02
fb1bc4eb-9c15-4354-b88a-7e99c542a42d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 17:09:27.491061+02	2026-01-24 17:39:28.311937+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 17:09:28.311937+02
ee65e369-c725-4b3f-aad5-644dcc998518	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 17:09:23.820123+02	2026-01-25 17:09:23.820123+02	2026-01-24 18:25:55.620704+02	\N	\N	2026-01-24 17:09:23.820123+02
f78f58f5-c10d-4d21-b2bc-53fe753c653b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 18:25:59.652774+02	2026-01-24 18:56:00.50035+02	\N	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 18:26:00.50035+02
0bbd56a9-f693-4cf0-bf20-66afc15b26d0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:05:57.819625+02	2026-01-24 19:35:58.662526+02	2026-01-24 19:06:09.75794+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:05:58.662526+02
fb484881-03ae-4266-9100-95d7c1ef2a42	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:05:53.236879+02	2026-01-25 19:05:53.236879+02	2026-01-24 20:38:07.538291+02	\N	\N	2026-01-24 19:05:53.236879+02
1e7753a7-b399-401e-b4b8-85a37c47a89a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:06:13.957058+02	2026-01-24 19:36:14.804353+02	2026-01-24 19:09:31.885887+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:06:14.804353+02
d0771502-17b4-4b64-80f4-7ec3d373f959	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-22 16:19:50.410072+02	2026-02-23 16:19:50.410072+02	2026-02-22 17:49:32.190634+02	\N	\N	2026-02-22 16:19:50.410072+02
f88a6693-94ea-4c43-912f-75999fe35ac6	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:09:36.196754+02	2026-01-24 19:39:37.082807+02	2026-01-24 19:10:18.719408+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:09:37.082807+02
767fb35c-da3a-47ba-8da0-9cbcdc6f7d1e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:10:22.918598+02	2026-01-24 19:40:23.777329+02	2026-01-24 19:15:32.118909+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:10:23.777329+02
0d898d07-d427-4acd-bb6e-9ce51007de3b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:15:35.911153+02	2026-01-24 19:45:36.775223+02	2026-01-24 19:26:01.521243+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:15:36.775223+02
9b1d589e-9751-4879-941e-aef7b766ede4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:26:05.600155+02	2026-01-24 19:56:06.465843+02	2026-01-24 19:32:11.561135+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:26:06.465843+02
cf41f87d-0ddd-4d70-8c90-4453177061ba	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:32:15.60253+02	2026-01-24 20:02:16.482691+02	2026-01-24 19:32:26.641657+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:32:16.482691+02
5081d170-4339-40a4-bf16-f1c554be7427	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:32:30.881839+02	2026-01-24 20:02:31.782387+02	2026-01-24 19:39:02.403692+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:32:31.782387+02
00909880-767b-4e5e-bc30-84c2273db066	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:39:06.524141+02	2026-01-24 20:09:07.430196+02	2026-01-24 19:53:51.076866+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:39:07.430196+02
22d20eb2-2f8e-4c04-b529-5dee9fc240bb	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 19:53:55.53186+02	2026-01-24 20:23:56.437731+02	2026-01-24 20:02:14.731829+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 19:53:56.437731+02
229a15b8-2875-414b-b439-8a7d6f91af49	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 20:02:19.050219+02	2026-01-24 20:32:19.939048+02	2026-01-24 20:07:06.419102+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 20:02:19.939048+02
b0e018a1-d376-422b-a36b-8402c4d3e503	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 20:07:10.580673+02	2026-01-24 20:37:11.472553+02	2026-01-24 20:09:35.765879+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 20:07:11.472553+02
393364c7-77d7-4a8f-aa93-15a4a82345c5	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 20:09:40.580411+02	2026-01-24 20:39:41.492421+02	2026-01-24 20:37:08.658425+02	127.0.0.1	Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36 Edg/144.0.0.0	2026-01-24 20:09:41.492421+02
18ae6e2e-4a81-4267-96aa-2a65cd067d52	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 20:42:10.099079+02	2026-01-25 20:42:10.099079+02	2026-01-24 20:43:56.180635+02	\N	\N	2026-01-24 20:42:10.099079+02
ceb59ec2-25e8-4919-ab85-cd14b6a68c05	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 20:43:59.977811+02	2026-01-25 20:43:59.977811+02	2026-01-24 21:01:53.819353+02	\N	\N	2026-01-24 20:43:59.977811+02
a05106b7-c8d5-44cb-a9c0-15dd909126c2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 21:01:58.257846+02	2026-01-25 21:01:58.257846+02	2026-01-24 22:18:25.27213+02	\N	\N	2026-01-24 21:01:58.257846+02
82e60b85-27a8-49cc-b974-72a48f6d1418	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 22:18:28.913924+02	2026-01-25 22:18:28.913924+02	2026-01-24 22:28:37.192307+02	\N	\N	2026-01-24 22:18:28.913924+02
0cf7353b-9b05-4ec3-9aff-9f900430a9be	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-24 22:28:40.912909+02	2026-01-25 22:28:40.912909+02	2026-01-25 13:45:30.323899+02	\N	\N	2026-01-24 22:28:40.912909+02
bd048439-5535-40ef-8cda-a6896ededb33	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-25 13:45:36.323853+02	2026-01-26 13:45:36.323853+02	2026-01-25 13:49:15.021632+02	\N	\N	2026-01-25 13:45:36.323853+02
f5dafd59-7c9f-446f-a220-5ace8508a05f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-25 13:49:18.921712+02	2026-01-26 13:49:18.921712+02	\N	\N	\N	2026-01-25 13:49:18.921712+02
a92875a9-5af9-4b48-adb8-ce7c0a64e78e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-27 10:26:12.96933+02	2026-01-28 10:26:12.96933+02	2026-01-27 20:07:38.991333+02	\N	\N	2026-01-27 10:26:12.96933+02
a7479a02-f4ea-4053-9419-e6ca6cfe6d5b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-27 20:07:42.983337+02	2026-01-28 20:07:42.983337+02	2026-01-27 20:15:20.906951+02	\N	\N	2026-01-27 20:07:42.983337+02
fdaaa6ce-d28b-43de-8715-93c5ffbb3ee0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-27 20:15:25.022912+02	2026-01-28 20:15:25.022912+02	2026-01-27 21:18:03.924978+02	\N	\N	2026-01-27 20:15:25.022912+02
e095fd48-97f9-428c-800b-8dfd9ad41993	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-27 21:18:08.435009+02	2026-01-28 21:18:08.435009+02	2026-01-28 07:05:13.368495+02	\N	\N	2026-01-27 21:18:08.435009+02
896c25df-82af-4e17-a5f7-2f61a1cb26fa	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-28 07:05:16.454261+02	2026-01-29 07:05:16.454261+02	2026-01-28 07:31:59.471134+02	\N	\N	2026-01-28 07:05:16.454261+02
b79c35a0-f890-44e1-8500-0403c393580a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-28 07:32:03.056812+02	2026-01-29 07:32:03.056812+02	\N	\N	\N	2026-01-28 07:32:03.056812+02
8d4023fb-e19d-454b-b18e-288e758716b7	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-30 11:06:18.272245+02	2026-01-31 11:06:18.272245+02	\N	\N	\N	2026-01-30 11:06:18.272245+02
d8ad23ab-be3e-4a66-8be1-972ddb3b1081	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-31 12:51:27.887887+02	2026-02-01 12:51:27.887887+02	2026-02-01 02:41:00.341841+02	\N	\N	2026-01-31 12:51:27.887887+02
99734a24-2cf0-492b-b957-18779921d739	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-01 02:41:03.374282+02	2026-02-02 02:41:03.374282+02	2026-02-01 04:10:17.459665+02	\N	\N	2026-02-01 02:41:03.374282+02
e45c9449-a9c0-43d6-a6f3-769564c7730a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-01 04:10:20.738619+02	2026-02-02 04:10:20.738619+02	2026-02-01 12:24:29.76722+02	\N	\N	2026-02-01 04:10:20.738619+02
b8a8c2f3-dc90-49a6-8ca3-8057fca4f2f7	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-01 12:24:33.795229+02	2026-02-02 12:24:33.795229+02	2026-02-02 10:13:54.249361+02	\N	\N	2026-02-01 12:24:33.795229+02
b040a253-4074-4cad-be42-933db3c4f7a9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-02 10:13:57.58721+02	2026-02-03 10:13:57.58721+02	2026-02-02 19:17:21.4632+02	\N	\N	2026-02-02 10:13:57.58721+02
610de393-efa4-4719-9891-761de56c3390	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-02 19:17:25.308643+02	2026-02-03 19:17:25.308643+02	2026-02-02 19:17:34.460991+02	\N	\N	2026-02-02 19:17:25.308643+02
9529e2d8-f270-46ce-988e-8f734006ccce	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-02 19:17:38.501756+02	2026-02-03 19:17:38.501756+02	2026-02-02 19:18:24.302741+02	\N	\N	2026-02-02 19:17:38.501756+02
d28f7967-7a32-460c-8c21-ab0355b9a4b0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-02 19:18:29.180535+02	2026-02-03 19:18:29.180535+02	2026-02-02 19:50:25.810613+02	\N	\N	2026-02-02 19:18:29.180535+02
440a2ff6-5044-43e3-8d55-f9cb28271e86	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-02 19:50:30.411113+02	2026-02-03 19:50:30.411113+02	2026-02-02 19:56:41.888552+02	\N	\N	2026-02-02 19:50:30.411113+02
c3d92ff8-2acd-4b95-bc62-25b3a9f853e1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-02 20:06:35.637768+02	2026-02-03 20:06:35.637768+02	\N	\N	\N	2026-02-02 20:06:35.637768+02
ef3ba008-aa28-4546-a65f-51c4fa839667	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-02 19:57:43.36957+02	2026-02-03 19:57:43.36957+02	2026-02-02 20:15:48.20568+02	\N	\N	2026-02-02 19:57:43.36957+02
f5f3639c-ed9c-4a5f-8434-04634bf95825	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-02 20:15:52.581458+02	2026-02-03 20:15:52.581458+02	\N	\N	\N	2026-02-02 20:15:52.581458+02
a614b059-fede-4d62-9090-ce8b3434ac87	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-04 10:33:14.225441+02	2026-02-05 10:33:14.225441+02	\N	\N	\N	2026-02-04 10:33:14.225441+02
af114a68-89ca-49a3-af2f-d792139b0408	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-04 09:46:33.753445+02	2026-02-05 09:46:33.753445+02	2026-02-04 11:19:58.652301+02	\N	\N	2026-02-04 09:46:33.753445+02
3262fd36-34b5-4a6e-b3cd-296c1b0e970e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-04 11:20:01.709785+02	2026-02-05 11:20:01.709785+02	\N	\N	\N	2026-02-04 11:20:01.709785+02
34f95cec-bf8c-4502-a05c-779b22b45b5b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-05 20:22:07.612668+02	2026-02-06 20:22:07.612668+02	\N	\N	\N	2026-02-05 20:22:07.612668+02
c86ed9c0-9fc3-4750-a278-e88385dcc60b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-05 20:26:13.676019+02	2026-02-06 20:26:13.676019+02	2026-02-05 22:45:44.43843+02	\N	\N	2026-02-05 20:26:13.676019+02
5b941d79-abac-4cb1-a00f-a8c1c068ec7d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-06 21:56:55.066727+02	2026-02-07 21:56:55.066727+02	2026-02-07 17:03:42.700901+02	\N	\N	2026-02-06 21:56:55.066727+02
ab3234ad-fbb6-48d6-b780-35a30ae895f9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-07 17:03:42.928673+02	2026-02-08 17:03:42.928673+02	2026-02-07 19:44:11.377282+02	\N	\N	2026-02-07 17:03:42.928673+02
6b9fbcd4-a55d-4364-b875-2e75867ea897	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-07 19:44:11.590344+02	2026-02-08 19:44:11.590344+02	\N	\N	\N	2026-02-07 19:44:11.590344+02
bbcdf42e-d017-480a-8b26-a2590998b860	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-07 23:54:30.582702+02	2026-02-08 23:54:30.582702+02	\N	\N	\N	2026-02-07 23:54:30.582702+02
42a3d25a-7cea-48a5-82de-b38a0318a257	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-08 20:51:42.38217+02	2026-02-09 20:51:42.38217+02	\N	\N	\N	2026-02-08 20:51:42.38217+02
2a31948c-26d6-4761-bd94-a0b6bf2a8256	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-09 10:06:36.322083+02	2026-02-10 10:06:36.322083+02	2026-02-09 10:07:21.056763+02	\N	\N	2026-02-09 10:06:36.322083+02
40fb7e50-eef1-46fa-9c7b-8c59d6766da9	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-09 10:07:25.821894+02	2026-02-10 10:07:25.821894+02	2026-02-09 10:08:39.539197+02	\N	\N	2026-02-09 10:07:25.821894+02
da6afad4-76c2-4549-9968-1ab970bc64d2	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-09 10:09:02.683918+02	2026-02-10 10:09:02.683918+02	\N	\N	\N	2026-02-09 10:09:02.683918+02
2ba32f15-85d7-4755-a1c4-52a7ed7a6a88	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-10 11:51:55.103786+02	2026-02-11 11:51:55.103786+02	2026-02-10 12:04:23.95146+02	\N	\N	2026-02-10 11:51:55.103786+02
461f0468-20d3-4466-8eda-cfc6e7f5539f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-10 12:05:55.424755+02	2026-02-11 12:05:55.424755+02	\N	\N	\N	2026-02-10 12:05:55.424755+02
d8b5695c-b11e-42fd-80a9-590d81eeb675	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-10 11:51:35.724734+02	2026-02-11 11:51:35.724734+02	2026-02-11 07:21:13.526777+02	\N	\N	2026-02-10 11:51:35.724734+02
5bdbf0be-ac30-4c13-b630-5427e7edf83b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-11 07:21:13.913002+02	2026-02-12 07:21:13.913002+02	\N	\N	\N	2026-02-11 07:21:13.913002+02
64a633dd-b42f-4630-9d6f-63b95f903f6b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-13 15:26:10.458787+02	2026-02-14 15:26:10.458787+02	2026-02-14 02:58:01.69456+02	\N	\N	2026-02-13 15:26:10.458787+02
21c1c2fb-ab7c-4ea2-a727-d02d01233047	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-14 02:58:02.340754+02	2026-02-15 02:58:02.340754+02	2026-02-15 01:41:55.823526+02	\N	\N	2026-02-14 02:58:02.340754+02
8f8cd38c-662d-4a60-9471-ff2fc58a2759	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-15 01:41:56.239499+02	2026-02-16 01:41:56.239499+02	\N	\N	\N	2026-02-15 01:41:56.239499+02
43037332-a9e7-4d94-be9c-e9c50cf3f8b0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-16 11:02:38.288148+02	2026-02-17 11:02:38.288148+02	\N	\N	\N	2026-02-16 11:02:38.288148+02
86606b4b-dab3-4a5a-9153-3baf3ac7aaec	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-16 20:30:27.159836+02	2026-02-17 20:30:27.159836+02	2026-02-17 19:02:46.336952+02	\N	\N	2026-02-16 20:30:27.159836+02
37c1b47a-4227-4828-aa2b-52c8aacde7c2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-17 11:32:09.873666+02	2026-02-18 11:32:09.873666+02	2026-02-18 09:14:43.305991+02	\N	\N	2026-02-17 11:32:09.873666+02
00a185ff-c9d3-489c-9033-f22b0ad33346	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 09:14:43.498511+02	2026-02-19 09:14:43.498511+02	\N	\N	\N	2026-02-18 09:14:43.498511+02
6d4b78d3-86a1-406d-95a4-26245ea08aca	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-17 19:02:46.572006+02	2026-02-18 19:02:46.572006+02	2026-02-18 14:29:12.290103+02	\N	\N	2026-02-17 19:02:46.572006+02
89a86036-2b79-4c3b-b8d3-f1a2ac641e06	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:29:12.505515+02	2026-02-19 14:29:12.505515+02	2026-02-19 13:26:38.587562+02	\N	\N	2026-02-18 14:29:12.505515+02
056ce3e2-c650-43f8-b444-7fcc58f5960b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 13:26:38.942487+02	2026-02-20 13:26:38.942487+02	\N	\N	\N	2026-02-19 13:26:38.942487+02
0f9ebc8f-394f-4f21-8242-abac1f7b27ed	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 09:17:47.329342+02	2026-02-20 09:17:47.329342+02	2026-02-19 13:42:47.099609+02	\N	\N	2026-02-19 09:17:47.329342+02
f8c1e092-2ee8-4f26-8723-855792f8bd09	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 13:42:47.453239+02	2026-02-20 13:42:47.453239+02	\N	\N	\N	2026-02-19 13:42:47.453239+02
a4cf36d8-7d99-4da4-9c19-996becf7a342	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:54:04.551835+02	2026-02-21 14:54:04.551835+02	\N	\N	\N	2026-02-20 14:54:04.551835+02
994628ed-3cf5-4d45-bb39-84be3b97e7cd	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-20 18:28:56.402033+02	2026-02-21 18:28:56.402033+02	\N	\N	\N	2026-02-20 18:28:56.402033+02
7b1961b4-28dd-4826-b9f6-41ba13b28fae	bac306fe-425f-4579-9a5c-c88c69e7a0ce	2026-02-21 15:42:16.78889+02	2026-02-22 15:42:16.78889+02	2026-02-21 15:42:52.125761+02	\N	\N	2026-02-21 15:42:16.78889+02
22eb4356-fa55-4c3a-bd36-e94fac61316b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 15:43:08.137175+02	2026-02-22 15:43:08.137175+02	\N	\N	\N	2026-02-21 15:43:08.137175+02
30ae141c-226d-4481-888c-9edc960e8c6f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-22 17:29:37.578874+02	2026-02-23 17:29:37.578874+02	2026-02-22 17:48:53.276447+02	\N	\N	2026-02-22 17:29:37.578874+02
feab6442-9f78-4d13-b0f1-edd77eb95229	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-22 17:49:32.358945+02	2026-02-23 17:49:32.358945+02	2026-02-22 19:47:58.799359+02	\N	\N	2026-02-22 17:49:32.358945+02
e8a234eb-7268-444b-9d85-b20314179736	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 15:43:52.920861+02	2026-02-23 15:43:52.920861+02	2026-02-22 19:13:53.096046+02	\N	\N	2026-02-22 15:43:52.920861+02
e74353c6-5ef0-4267-9c28-69eed0686028	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 19:13:53.300251+02	2026-02-23 19:13:53.300251+02	2026-02-22 21:41:40.410699+02	\N	\N	2026-02-22 19:13:53.300251+02
6e7a45ab-ef9b-4476-8c1c-f9f36794d40b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-22 21:45:59.871986+02	2026-02-23 21:45:59.871986+02	2026-02-22 21:46:59.616547+02	\N	\N	2026-02-22 21:45:59.871986+02
17e026ef-b483-4b2d-8c68-688569e193ef	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-22 21:48:28.997888+02	2026-02-23 21:48:28.997888+02	\N	\N	\N	2026-02-22 21:48:28.997888+02
d057472f-a5d0-4971-8d3a-d73119cb83c4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 21:41:40.826784+02	2026-02-23 21:41:40.826784+02	2026-02-23 21:30:03.275549+02	\N	\N	2026-02-22 21:41:40.826784+02
35633dab-e9ad-472c-8b15-aa864314afdc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 21:30:03.666232+02	2026-02-24 21:30:03.666232+02	2026-02-23 21:52:24.139216+02	\N	\N	2026-02-23 21:30:03.666232+02
ff0824ab-28f2-43cd-be3b-ca75d96f7058	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 21:52:37.860188+02	2026-02-24 21:52:37.860188+02	\N	\N	\N	2026-02-23 21:52:37.860188+02
007895db-ca32-4f24-beae-419980b5c865	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 21:52:28.504664+02	2026-02-24 21:52:28.504664+02	2026-02-24 14:50:37.241293+02	\N	\N	2026-02-23 21:52:28.504664+02
7871a403-5e52-48c8-abde-976e492c979a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-24 14:50:37.489911+02	2026-02-25 14:50:37.489911+02	2026-02-24 14:58:49.907072+02	\N	\N	2026-02-24 14:50:37.489911+02
e6d9994b-ba92-4528-8f85-eae5fc512708	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-24 21:53:11.658443+02	2026-02-25 21:53:11.658443+02	\N	\N	\N	2026-02-24 21:53:11.658443+02
d495806b-f31a-4cc0-b362-bc222fa9870a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-24 14:58:50.240191+02	2026-02-25 14:58:50.240191+02	2026-02-25 10:49:16.049406+02	\N	\N	2026-02-24 14:58:50.240191+02
d22b1c71-1650-42ca-95e7-90c3f0a57a52	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-25 10:49:16.449988+02	2026-02-26 10:49:16.449988+02	2026-02-25 15:03:13.222083+02	\N	\N	2026-02-25 10:49:16.449988+02
3fc730d2-306b-4275-8b99-e5e1f9436de0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:03:29.265007+02	2026-02-26 15:03:29.265007+02	2026-02-26 07:50:26.117318+02	\N	\N	2026-02-25 15:03:29.265007+02
9deb0588-1e3f-41f5-9518-270001679227	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-26 07:50:26.398237+02	2026-02-27 07:50:26.398237+02	2026-02-26 07:50:37.3255+02	\N	\N	2026-02-26 07:50:26.398237+02
8b6f51c1-482e-4ca5-a3f8-c6992701d05f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-26 07:50:42.154063+02	2026-02-27 07:50:42.154063+02	\N	\N	\N	2026-02-26 07:50:42.154063+02
16217357-dc5a-457a-91c9-a0af24266d04	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-28 07:57:06.717547+02	2026-03-01 07:57:06.717547+02	\N	\N	\N	2026-02-28 07:57:06.717547+02
\.


--
-- Data for Name: checklist_instance_items; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_instance_items (id, instance_id, template_item_id, status, completed_by, completed_at, skipped_reason, failure_reason, template_item_key) FROM stdin;
f31f7537-8252-42e8-8966-a116b381ae6c	f7231a9c-56ab-4376-914b-95c29d8ae45e	47d610bf-91b1-49f1-9c61-ddc41dfcf425	PENDING	\N	\N	\N	\N	\N
0082e69c-e916-4404-9db2-aea855d0c934	f7231a9c-56ab-4376-914b-95c29d8ae45e	aadc3878-b0f7-4649-b316-6c2adc90763b	PENDING	\N	\N	\N	\N	\N
61454a83-67fa-4113-9de5-f0e26d8df90a	f7231a9c-56ab-4376-914b-95c29d8ae45e	455c9200-859a-4024-a11c-88161160f717	PENDING	\N	\N	\N	\N	\N
396f7707-8180-4e87-b161-c4c6dab2dd4b	f7231a9c-56ab-4376-914b-95c29d8ae45e	2eb72bfc-4949-4e76-a7d8-81436bcabf11	PENDING	\N	\N	\N	\N	\N
e1b0712f-5046-4ecd-a3b8-936911166b46	f7231a9c-56ab-4376-914b-95c29d8ae45e	8ec5a4e8-16c7-42f7-9812-1ba653782100	PENDING	\N	\N	\N	\N	\N
060f5e39-463a-46a6-9531-e796a003fba2	f7231a9c-56ab-4376-914b-95c29d8ae45e	9ccefdde-180a-4998-aa38-e8a11f49100c	PENDING	\N	\N	\N	\N	\N
744c8b30-3f4b-41bf-b68e-d31d8dfd5103	f7231a9c-56ab-4376-914b-95c29d8ae45e	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	PENDING	\N	\N	\N	\N	\N
14d500ea-9448-4986-8c6b-0d11f4916b9b	2fe240c2-e966-4f7f-acf9-d5f9192e0880	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
b8ec907f-4502-41cb-bfba-0e4e9d4fb241	2fe240c2-e966-4f7f-acf9-d5f9192e0880	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
3bad7373-541d-4d07-88b3-3515241bc463	2fe240c2-e966-4f7f-acf9-d5f9192e0880	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
76fbd308-130d-475e-80fb-60799c87b00c	2fe240c2-e966-4f7f-acf9-d5f9192e0880	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
f2e86d76-7dae-4f45-a205-3ed0e3c00802	2fe240c2-e966-4f7f-acf9-d5f9192e0880	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
19d34fe5-58c6-4ab4-9c56-fb601178b2e2	2fe240c2-e966-4f7f-acf9-d5f9192e0880	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
6499654a-517b-403a-9bc2-13191db2a957	2fe240c2-e966-4f7f-acf9-d5f9192e0880	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
527c3ce0-001b-401c-87cc-ec979c689e58	2fe240c2-e966-4f7f-acf9-d5f9192e0880	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
dce89faf-3838-427c-991f-17fcc1b8d823	2fe240c2-e966-4f7f-acf9-d5f9192e0880	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
b123775d-8f0c-4a48-8ddc-dc81201a93d6	2fe240c2-e966-4f7f-acf9-d5f9192e0880	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
c5cc790a-1c43-4066-b7c4-23c6889c952f	2fe240c2-e966-4f7f-acf9-d5f9192e0880	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
4d1ba27c-b945-4d26-9436-b87c50a4bd57	2fe240c2-e966-4f7f-acf9-d5f9192e0880	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
6a2efd76-2d2a-4564-8eec-6f9caf4ebafe	2fe240c2-e966-4f7f-acf9-d5f9192e0880	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
4add02fa-5070-46b7-858c-5f23c00355e5	2fe240c2-e966-4f7f-acf9-d5f9192e0880	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
493dd7fd-7cfa-47a8-ace0-e90337346ba2	2fe240c2-e966-4f7f-acf9-d5f9192e0880	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
349000a7-fce3-450f-a33b-e320daee84d2	2fe240c2-e966-4f7f-acf9-d5f9192e0880	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
fa210e5f-51b1-4b51-a7be-b35b94273d15	2fe240c2-e966-4f7f-acf9-d5f9192e0880	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
a99e76fc-7991-4d95-ba98-7d84f5e69b52	2fe240c2-e966-4f7f-acf9-d5f9192e0880	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
f657ad74-5cc3-4dac-96ef-11015c433677	2fe240c2-e966-4f7f-acf9-d5f9192e0880	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
3b9ba1e4-bf2d-4043-a019-fb8a3f7700be	2fe240c2-e966-4f7f-acf9-d5f9192e0880	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
f4bba61a-0d69-4f50-8851-0d7daee991cc	2fe240c2-e966-4f7f-acf9-d5f9192e0880	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
6477eafb-80f7-4df5-b598-c01c7a2008bd	f7231a9c-56ab-4376-914b-95c29d8ae45e	767595cb-223a-4b4a-b580-54e1ea732738	PENDING	\N	\N	\N	\N	\N
69852d9c-19e2-4ea5-8e56-c66af529ba99	2fe240c2-e966-4f7f-acf9-d5f9192e0880	0f249e92-0699-43cc-a19d-2b547b1659de	IN_PROGRESS	\N	\N	\N	\N	\N
0a366f3b-f74e-4df2-84f8-50a7d06b7050	2fe240c2-e966-4f7f-acf9-d5f9192e0880	98e51e44-8587-429f-afc9-d3dd6ff7cac2	IN_PROGRESS	\N	\N	\N	\N	\N
a782ec4d-9138-41d0-bd8c-54076a47bdc5	2fe240c2-e966-4f7f-acf9-d5f9192e0880	4f9c230a-af95-4373-9b99-fb119172edf5	IN_PROGRESS	\N	\N	\N	\N	\N
f6b05d1a-2a39-4a2b-8c41-4b939f52e79a	2fe240c2-e966-4f7f-acf9-d5f9192e0880	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	IN_PROGRESS	\N	\N	\N	\N	\N
346a59e9-60af-4a0f-9fcd-10e5cd3ef269	2fe240c2-e966-4f7f-acf9-d5f9192e0880	831c3194-80eb-4e0e-a034-e6f21a2dc121	IN_PROGRESS	\N	\N	\N	\N	\N
c2fc8bd1-9ed5-4972-a9b4-5c7d432f8f52	2fe240c2-e966-4f7f-acf9-d5f9192e0880	6d016308-d725-4dbc-9cc9-65117ebe17c7	IN_PROGRESS	\N	\N	\N	\N	\N
2461598e-b183-4772-8338-e0fda14d1f5b	2fe240c2-e966-4f7f-acf9-d5f9192e0880	c082421d-e425-483a-af25-9d0bc34d3994	IN_PROGRESS	\N	\N	\N	\N	\N
85a83843-2808-4d45-ae2e-3d4599a0bdfd	487da13a-da3c-4b1d-adc2-b40f6839e394	98e51e44-8587-429f-afc9-d3dd6ff7cac2	PENDING	\N	\N	\N	\N	\N
3d2a4e25-d543-48a0-9a31-627391569a26	487da13a-da3c-4b1d-adc2-b40f6839e394	4f9c230a-af95-4373-9b99-fb119172edf5	PENDING	\N	\N	\N	\N	\N
a3f0231f-eff2-4fd3-b7a4-30e25e0e8ae6	487da13a-da3c-4b1d-adc2-b40f6839e394	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	PENDING	\N	\N	\N	\N	\N
885e7ecb-dc81-40c3-975f-547961917876	487da13a-da3c-4b1d-adc2-b40f6839e394	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
123b5862-6298-46cd-8bc7-3767e1e6657b	487da13a-da3c-4b1d-adc2-b40f6839e394	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
16541fc4-c137-4a30-abd2-980f26d67ec6	487da13a-da3c-4b1d-adc2-b40f6839e394	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
038cf2af-84e7-4d58-95fb-0715944c4228	487da13a-da3c-4b1d-adc2-b40f6839e394	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
a307e53b-9b5e-4ba5-befa-590526bf154d	487da13a-da3c-4b1d-adc2-b40f6839e394	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
dd8f637a-095c-4fc7-90b2-788a9b210927	487da13a-da3c-4b1d-adc2-b40f6839e394	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
21dbad88-3b79-475c-80af-b0d340e2a8cc	487da13a-da3c-4b1d-adc2-b40f6839e394	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
5ffcb9aa-eb01-46e9-a098-f620ecaa989d	487da13a-da3c-4b1d-adc2-b40f6839e394	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
7d63d972-2b54-4ddc-8ad5-dfd2b5d6aa99	487da13a-da3c-4b1d-adc2-b40f6839e394	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
74a21b70-c4a0-46fc-9459-ca90de246884	487da13a-da3c-4b1d-adc2-b40f6839e394	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
e550f157-8807-426a-bed4-20a8b858ee0a	487da13a-da3c-4b1d-adc2-b40f6839e394	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
68fc016c-c71d-4947-b891-2bc225e8c757	487da13a-da3c-4b1d-adc2-b40f6839e394	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
07e68cd5-89f5-41b4-ad23-7df5b05d2f20	487da13a-da3c-4b1d-adc2-b40f6839e394	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
ee5cfd47-2783-4afc-94d5-42905fa8cc33	487da13a-da3c-4b1d-adc2-b40f6839e394	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
3cd77cc4-1355-4ec6-8900-3b941bebc80d	487da13a-da3c-4b1d-adc2-b40f6839e394	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
81516708-c94b-4a0c-a4bb-22b9662673cd	487da13a-da3c-4b1d-adc2-b40f6839e394	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
f7236f9a-1dc8-4656-96c6-70372ed7d7ae	487da13a-da3c-4b1d-adc2-b40f6839e394	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
e9128616-802f-4563-b85f-1bf3a0ffc4e3	487da13a-da3c-4b1d-adc2-b40f6839e394	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
3af2f1da-1b01-4c4d-b90c-68f2261a358c	487da13a-da3c-4b1d-adc2-b40f6839e394	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
097894a2-ccbd-4896-9d17-527ee16f8872	487da13a-da3c-4b1d-adc2-b40f6839e394	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
adcb1117-f62f-48ed-8900-187900482db1	487da13a-da3c-4b1d-adc2-b40f6839e394	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
ee6ed1a3-7b2f-4835-84c0-02644c914ad4	487da13a-da3c-4b1d-adc2-b40f6839e394	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
d69c4da8-d44b-4d31-bcfb-258256cf7382	487da13a-da3c-4b1d-adc2-b40f6839e394	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
aabee352-ddd9-4ab7-b0dd-88973b6311c3	487da13a-da3c-4b1d-adc2-b40f6839e394	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
c33dad2c-c04c-410d-a340-64a7e636fe71	487da13a-da3c-4b1d-adc2-b40f6839e394	0f249e92-0699-43cc-a19d-2b547b1659de	IN_PROGRESS	\N	\N	\N	\N	\N
a38961d0-920b-470a-a585-ea2338a4a08e	da729dd5-505e-4e9b-96bb-20f4ed68e715	1e21e2ee-762c-4b00-aad7-18d0121f5208	PENDING	\N	\N	\N	\N	\N
291c7bd5-054e-4f1b-9ebd-081e386d9f17	da729dd5-505e-4e9b-96bb-20f4ed68e715	94d7d962-a032-494d-939c-a2b4ba4034e2	PENDING	\N	\N	\N	\N	\N
2a4cc8f3-1aca-4fea-8e34-8efc48996f47	da729dd5-505e-4e9b-96bb-20f4ed68e715	e4c0e5c3-249a-403f-8133-bf28e32eff53	PENDING	\N	\N	\N	\N	\N
872d0c4d-747f-4b0a-bf87-ac63240b1e12	da729dd5-505e-4e9b-96bb-20f4ed68e715	e54f605e-b0b8-4e50-953a-1744c669038f	PENDING	\N	\N	\N	\N	\N
2ede728f-8a46-4247-a52e-afc37f09eb03	da729dd5-505e-4e9b-96bb-20f4ed68e715	027e2b6b-09af-43d2-a257-fd010be89517	PENDING	\N	\N	\N	\N	\N
527bbe56-3234-455b-a634-a64fa9962d97	da729dd5-505e-4e9b-96bb-20f4ed68e715	33a83415-49ba-4192-a686-89a560baa8b9	PENDING	\N	\N	\N	\N	\N
3b7ebd2b-830b-4a34-b6e3-afb208a1b894	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	4f9c230a-af95-4373-9b99-fb119172edf5	PENDING	\N	\N	\N	\N	\N
a5da53b0-3f20-4851-96de-cc6ced4e80e1	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	PENDING	\N	\N	\N	\N	\N
de2f29a4-a38c-45e0-8a10-58b00af2e810	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
ba8ae312-4143-487e-a6c3-d3ab8ebc7fe2	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
abeab67c-e323-4c3d-9a20-6d4512db43eb	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
d5e96967-ea05-4f66-a46d-3707592e7246	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
17b00cbc-dac4-43b6-9a58-cc4cbe67270a	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
8c0e2bea-8e1c-4ebf-8343-f073f467c75d	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
2abd59a4-ed87-4fbb-83d2-f1558af4766b	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
b18a5cdc-ebf2-4abb-8bd8-52efb44c7d4e	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
e86736b6-b84d-4d37-93e8-efb9bbbce8e9	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
cb70cc2c-c0ff-4bfb-a4e6-9441567dbd9d	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
00a437d2-3411-4d88-9217-aa592c996e66	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
c6e23674-436b-4db3-999e-2f352824f236	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
0850b0a7-676e-4ab4-8541-283f4b24b156	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
9b7aaeaa-3b82-44e2-8e9d-3e59f6561788	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
19a0a3ad-ff3c-4b8d-8610-ad1c311856de	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
c1971c7a-d73d-40cf-9e94-1182dd64d4b1	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
7dc58151-9885-4eff-ad0a-cf22446d8ca6	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
5ef806ea-b9d1-495e-b38b-8e9a5e63432c	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
952a61d2-8938-432e-aa97-9b81643e7ac2	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
6423806c-fb09-4945-ab83-658127d0090d	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
6c1d07f8-5871-4f93-b1bf-ede278b16a6d	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
ebb2817f-6bd5-40ed-b318-93bfcd35e48f	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
f36c90ab-cfb3-4dd1-a419-ba5c060870ca	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
0bc2f6af-0c6e-4e71-98f0-a77e636eefdf	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
7c225065-bc1e-4c20-9890-cae6c46813b6	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	0f249e92-0699-43cc-a19d-2b547b1659de	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09 11:11:22.502394+02	\N	\N	\N
01e20784-f15e-4cc0-934e-0de2ece874b3	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	98e51e44-8587-429f-afc9-d3dd6ff7cac2	IN_PROGRESS	\N	\N	\N	\N	\N
c9c42b8d-bbf1-4464-a261-8de966234073	6ae1d606-2a12-44c5-8359-93c52e027356	4f9c230a-af95-4373-9b99-fb119172edf5	PENDING	\N	\N	\N	\N	\N
bf9f5098-0b28-4cf7-8941-676dedc9c055	6ae1d606-2a12-44c5-8359-93c52e027356	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	PENDING	\N	\N	\N	\N	\N
e717ae61-15fb-49d0-b165-640cb9475be4	6ae1d606-2a12-44c5-8359-93c52e027356	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
8627269b-1f15-4aa2-8975-a60a5d7bf366	6ae1d606-2a12-44c5-8359-93c52e027356	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
d1d9a4c1-c7dc-4165-a7e7-17d9b9b3e632	6ae1d606-2a12-44c5-8359-93c52e027356	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
683d80f5-c4d3-4dec-8623-c5b44160e250	6ae1d606-2a12-44c5-8359-93c52e027356	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
f39a3fef-7477-4ad7-beaa-999120825bb8	6ae1d606-2a12-44c5-8359-93c52e027356	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
dc6a8ee0-970d-4ae5-a59f-0b48a180b710	6ae1d606-2a12-44c5-8359-93c52e027356	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
80d78b99-8286-46b0-9da2-3ffb9c4c9661	6ae1d606-2a12-44c5-8359-93c52e027356	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
227e5908-97dc-4ae4-bcbe-43f3293d2b56	6ae1d606-2a12-44c5-8359-93c52e027356	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
7cb8a9ae-6ba8-4218-8a05-e8a3b9964b8a	6ae1d606-2a12-44c5-8359-93c52e027356	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
59efab10-fcc5-496e-ae33-68fcd414fd4a	6ae1d606-2a12-44c5-8359-93c52e027356	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
9e0f30a2-bdfe-413b-8181-9456defe27b5	6ae1d606-2a12-44c5-8359-93c52e027356	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
d30f4e14-214c-4548-8f37-f381024355a3	6ae1d606-2a12-44c5-8359-93c52e027356	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
140dde6f-aca7-4dc9-be0f-ab1a13d804e7	6ae1d606-2a12-44c5-8359-93c52e027356	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
90e1f80b-b4bc-4520-b20d-10fc156831f5	6ae1d606-2a12-44c5-8359-93c52e027356	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
e31f7aca-8619-4978-9c78-b7dc7c324853	6ae1d606-2a12-44c5-8359-93c52e027356	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
daf07e6d-f23d-428a-bafd-3ddd6b547720	6ae1d606-2a12-44c5-8359-93c52e027356	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
c9496f82-4652-42f2-acf8-95275332bf60	6ae1d606-2a12-44c5-8359-93c52e027356	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
e91f6fef-6d9c-4cd8-99e8-7962b8ed88a3	6ae1d606-2a12-44c5-8359-93c52e027356	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
01d4c15b-1291-41e7-912f-91f6fa3a9d97	6ae1d606-2a12-44c5-8359-93c52e027356	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
485dee80-4813-432a-b806-51580cfa70b6	6ae1d606-2a12-44c5-8359-93c52e027356	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
a588b799-5a2f-4169-97e6-6c5efc993095	6ae1d606-2a12-44c5-8359-93c52e027356	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
541f0e9d-d528-4110-b6c8-af671b9a4b85	6ae1d606-2a12-44c5-8359-93c52e027356	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
4aacb79c-0d7b-4b0b-b9cd-4a9bd45e57ef	6ae1d606-2a12-44c5-8359-93c52e027356	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
8bbc81b7-8574-4533-bed4-21b30fa362f7	6ae1d606-2a12-44c5-8359-93c52e027356	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
966c8310-0eab-4727-b6ff-daf48aeae197	6ae1d606-2a12-44c5-8359-93c52e027356	0f249e92-0699-43cc-a19d-2b547b1659de	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-10 13:13:05.197658+02	\N	\N	\N
c1bf3258-1ea1-408d-93cb-cc7f6bd126aa	6ae1d606-2a12-44c5-8359-93c52e027356	98e51e44-8587-429f-afc9-d3dd6ff7cac2	IN_PROGRESS	\N	\N	\N	\N	\N
bd75df53-8f10-412a-999f-b12ddce771d6	c8fc3940-327a-4bd3-b1d3-81037eb061fc	0f249e92-0699-43cc-a19d-2b547b1659de	PENDING	\N	\N	\N	\N	\N
9984f384-7b06-4d7e-a8ba-1132e69ec32d	c8fc3940-327a-4bd3-b1d3-81037eb061fc	98e51e44-8587-429f-afc9-d3dd6ff7cac2	PENDING	\N	\N	\N	\N	\N
6a3450fe-81b8-4e83-880b-0b5b56ee9cac	c8fc3940-327a-4bd3-b1d3-81037eb061fc	4f9c230a-af95-4373-9b99-fb119172edf5	PENDING	\N	\N	\N	\N	\N
1ed4e8c1-6686-45bb-9273-5f0a6f0d010e	c8fc3940-327a-4bd3-b1d3-81037eb061fc	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	PENDING	\N	\N	\N	\N	\N
7eccdea9-5f1f-4139-844c-b97d91d75204	c8fc3940-327a-4bd3-b1d3-81037eb061fc	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
a26ced07-fb45-4dda-ae41-d991c6698dd3	c8fc3940-327a-4bd3-b1d3-81037eb061fc	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
e3618f9b-26f4-4f30-b971-2993cabd2a06	c8fc3940-327a-4bd3-b1d3-81037eb061fc	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
a03856be-52d9-4229-aa7d-9c78cfca8adf	c8fc3940-327a-4bd3-b1d3-81037eb061fc	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
6d5ecd40-e5b8-4195-97f1-7de7f4ba0d0a	c8fc3940-327a-4bd3-b1d3-81037eb061fc	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
36a0f001-8789-4da4-99cd-6054fbbaf477	c8fc3940-327a-4bd3-b1d3-81037eb061fc	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
e54bb612-d3be-4415-ba7b-0aa519baa61f	c8fc3940-327a-4bd3-b1d3-81037eb061fc	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
c87e7f3d-08fd-491b-b10f-be672f9eddc6	c8fc3940-327a-4bd3-b1d3-81037eb061fc	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
be09b661-166e-4cc5-99c9-6a2a95252a16	c8fc3940-327a-4bd3-b1d3-81037eb061fc	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
e0294b6b-0b08-4703-99eb-417f1c2bc6a7	c8fc3940-327a-4bd3-b1d3-81037eb061fc	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
44876a58-76bb-45a3-b5f8-dc35169be7dd	c8fc3940-327a-4bd3-b1d3-81037eb061fc	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
8518e5f1-2218-4d74-9ce0-116a1cf899a7	c8fc3940-327a-4bd3-b1d3-81037eb061fc	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
62c05a3a-a669-46ff-8757-e6de75054b36	c8fc3940-327a-4bd3-b1d3-81037eb061fc	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
0fb3ce7a-ae0a-4f3c-9542-aafcfbcecaa6	c8fc3940-327a-4bd3-b1d3-81037eb061fc	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
85ed6377-156a-4531-b026-3681b6d4de3c	c8fc3940-327a-4bd3-b1d3-81037eb061fc	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
e29e430a-bb01-4679-8729-fe1f8744b6f6	c8fc3940-327a-4bd3-b1d3-81037eb061fc	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
87d40984-9830-4305-9e41-0975c66f662f	c8fc3940-327a-4bd3-b1d3-81037eb061fc	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
ad98fd1b-f5e6-44d7-9a49-b015e11ebcf2	c8fc3940-327a-4bd3-b1d3-81037eb061fc	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
6c8947b8-862e-45ad-a08e-8aa366409a90	c8fc3940-327a-4bd3-b1d3-81037eb061fc	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
c440053f-1391-4106-b9c8-157c667d93c8	c8fc3940-327a-4bd3-b1d3-81037eb061fc	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
5e5ce838-da76-49fc-a7dd-cb11ed6dd7ef	c8fc3940-327a-4bd3-b1d3-81037eb061fc	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
ea9171b3-7cfa-41ca-8d8c-8b582476b2a2	c8fc3940-327a-4bd3-b1d3-81037eb061fc	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
adc421fd-047b-493e-b74b-39c49460be7d	c8fc3940-327a-4bd3-b1d3-81037eb061fc	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
1bca2ce4-82d9-4d1a-b9f1-45ff1f07a6af	c8fc3940-327a-4bd3-b1d3-81037eb061fc	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
14eddaf0-ef11-486a-b1fd-705cf5144d2b	621e6294-8436-4496-8fdb-4c18c29b227a	98e51e44-8587-429f-afc9-d3dd6ff7cac2	PENDING	\N	\N	\N	\N	\N
07eb8206-8adc-4f4f-929c-5001fb98f07f	621e6294-8436-4496-8fdb-4c18c29b227a	4f9c230a-af95-4373-9b99-fb119172edf5	PENDING	\N	\N	\N	\N	\N
907b7f31-ffdd-4358-b62e-abe000c1c0bc	621e6294-8436-4496-8fdb-4c18c29b227a	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	PENDING	\N	\N	\N	\N	\N
3d0d14a7-7fa3-4cc6-bf9a-b1a18155ab54	621e6294-8436-4496-8fdb-4c18c29b227a	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
3cc380f2-848e-4960-bc9d-225fab6dbfae	621e6294-8436-4496-8fdb-4c18c29b227a	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
e0378796-c0d9-409a-a12a-4f42f43557ce	621e6294-8436-4496-8fdb-4c18c29b227a	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
22d0a104-8750-413a-bf6e-4d9e41f5a1a9	621e6294-8436-4496-8fdb-4c18c29b227a	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
cf1bc897-f5f6-41f9-bd2b-7404cf101492	621e6294-8436-4496-8fdb-4c18c29b227a	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
1651a7cc-b681-4879-a6eb-3267f9cdf4f6	621e6294-8436-4496-8fdb-4c18c29b227a	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
60a7cf25-b8a4-4fee-8b6c-823895fb9d83	621e6294-8436-4496-8fdb-4c18c29b227a	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
07920aa4-92c1-4186-af69-b2a195f65988	621e6294-8436-4496-8fdb-4c18c29b227a	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
60999f55-0223-403c-9e6a-18cbfee9d753	621e6294-8436-4496-8fdb-4c18c29b227a	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
5735d025-0a98-4008-a491-5675e8778f43	621e6294-8436-4496-8fdb-4c18c29b227a	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
94bdc36b-f7c8-459b-8d3e-e90318398db9	621e6294-8436-4496-8fdb-4c18c29b227a	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
cba55a5c-e96f-4e50-8600-9c69e4be213e	621e6294-8436-4496-8fdb-4c18c29b227a	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
65842e2f-cc93-4f95-bb3e-6218b59c61b3	621e6294-8436-4496-8fdb-4c18c29b227a	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
a5488a02-734f-4313-aecf-2f1cf1b18d83	621e6294-8436-4496-8fdb-4c18c29b227a	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
0bc02d7c-8558-4f0a-bbc8-ae2b43fbd08d	621e6294-8436-4496-8fdb-4c18c29b227a	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
d04bd624-3e19-4697-9916-ec4f6efc2973	621e6294-8436-4496-8fdb-4c18c29b227a	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
d5ab1eb5-2c55-4dde-8412-45b988a49920	621e6294-8436-4496-8fdb-4c18c29b227a	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
f5047356-f0c8-418a-896f-add645efe947	621e6294-8436-4496-8fdb-4c18c29b227a	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
2e83a47d-68ad-4e28-aafd-12ec851a7083	621e6294-8436-4496-8fdb-4c18c29b227a	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
e270f612-5edd-4326-8c97-009bfdcd9b19	621e6294-8436-4496-8fdb-4c18c29b227a	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
3962bbe1-930d-4089-99d9-8c73d138e32a	621e6294-8436-4496-8fdb-4c18c29b227a	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
83d2356e-1719-43c0-8305-ac6a2b509015	621e6294-8436-4496-8fdb-4c18c29b227a	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
a62568d9-2fec-4594-867c-978240cd7c89	621e6294-8436-4496-8fdb-4c18c29b227a	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
4b7d0286-2d87-4b3c-b4c4-9d4529752ea7	621e6294-8436-4496-8fdb-4c18c29b227a	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
1827f9fd-276a-485d-a3f8-42763e6ad566	621e6294-8436-4496-8fdb-4c18c29b227a	0f249e92-0699-43cc-a19d-2b547b1659de	IN_PROGRESS	\N	\N	\N	\N	\N
907fbf31-dae3-4827-ae75-f86fe62ecef6	03a079fd-78c9-4199-b3f4-f906cf9e83b6	0f249e92-0699-43cc-a19d-2b547b1659de	PENDING	\N	\N	\N	\N	\N
6e79d75e-304b-42ea-bfc1-c5262a6166ac	03a079fd-78c9-4199-b3f4-f906cf9e83b6	98e51e44-8587-429f-afc9-d3dd6ff7cac2	PENDING	\N	\N	\N	\N	\N
006c34f7-2c1c-44a2-883f-4a2c7e9c9acb	03a079fd-78c9-4199-b3f4-f906cf9e83b6	4f9c230a-af95-4373-9b99-fb119172edf5	PENDING	\N	\N	\N	\N	\N
ba4f829d-19d3-4766-8672-4ceb542906a7	03a079fd-78c9-4199-b3f4-f906cf9e83b6	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	PENDING	\N	\N	\N	\N	\N
d641ba69-50d0-4bde-8ff9-b00975cf4d70	03a079fd-78c9-4199-b3f4-f906cf9e83b6	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
e6eccc31-d305-4576-84f4-e707eabe02e9	03a079fd-78c9-4199-b3f4-f906cf9e83b6	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
b75b46a7-e756-4f31-947d-59fc688b1b4e	03a079fd-78c9-4199-b3f4-f906cf9e83b6	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
8b3489b2-28e3-48d7-a6f0-20597d7e3dac	03a079fd-78c9-4199-b3f4-f906cf9e83b6	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
d1a2d697-5f25-4a0a-86f4-b5723a8d0687	03a079fd-78c9-4199-b3f4-f906cf9e83b6	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
1d2071a6-1b42-4d7f-ac82-388f445b8d31	03a079fd-78c9-4199-b3f4-f906cf9e83b6	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
31c5ad7d-836d-469c-9a71-732ed5de7df9	03a079fd-78c9-4199-b3f4-f906cf9e83b6	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
511c422e-c4d4-4d9f-96ea-bf34746a08e8	03a079fd-78c9-4199-b3f4-f906cf9e83b6	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
8ab1b8a8-2baa-4cb2-9961-e69081980baf	03a079fd-78c9-4199-b3f4-f906cf9e83b6	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
1e6b7a6a-2627-4bf5-8633-7e90a8f79daf	03a079fd-78c9-4199-b3f4-f906cf9e83b6	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
aa8de1db-e287-4c59-9fda-e3c4b3c9fff9	03a079fd-78c9-4199-b3f4-f906cf9e83b6	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
6193af4b-e4df-441b-ac7e-44861c6c2951	03a079fd-78c9-4199-b3f4-f906cf9e83b6	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
c0d19a54-9eb9-4700-8bfc-d10cc30756dd	03a079fd-78c9-4199-b3f4-f906cf9e83b6	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
70346019-1e21-4246-b663-91866320bf80	03a079fd-78c9-4199-b3f4-f906cf9e83b6	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
de299ef7-687a-4b06-8044-7875f4bca455	03a079fd-78c9-4199-b3f4-f906cf9e83b6	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
280fff55-a243-4df7-91a1-9501e4432dcf	03a079fd-78c9-4199-b3f4-f906cf9e83b6	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
ba5f4f43-666d-4434-88a1-c4f711353cb7	03a079fd-78c9-4199-b3f4-f906cf9e83b6	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
c958db23-19fa-4560-b31a-cf71c6faa707	03a079fd-78c9-4199-b3f4-f906cf9e83b6	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
9a85e224-2164-4785-8c3c-ad847fcf657f	03a079fd-78c9-4199-b3f4-f906cf9e83b6	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
85e059ff-fa29-45c3-b98b-c62f6aba32a9	03a079fd-78c9-4199-b3f4-f906cf9e83b6	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
389a8736-b5fb-40ea-9270-7855e9804884	03a079fd-78c9-4199-b3f4-f906cf9e83b6	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
07e4557c-f7e0-4a80-a666-1d6d25f18bca	03a079fd-78c9-4199-b3f4-f906cf9e83b6	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
e110203e-37b1-49c4-a0b2-76d1f27c0058	03a079fd-78c9-4199-b3f4-f906cf9e83b6	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
7e209bb5-17f8-4a08-9ee1-14a9de56edb1	03a079fd-78c9-4199-b3f4-f906cf9e83b6	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
2c946071-230b-467f-9857-f1a415ef2b0b	120cce13-900a-4a3c-a901-dbb5283e38a2	93726cff-3138-48ed-a499-2bcb12e7a12e	PENDING	\N	\N	\N	\N	\N
f25df3eb-3ba5-490c-b52d-9da0e4fd5748	120cce13-900a-4a3c-a901-dbb5283e38a2	1db36b1a-5d7b-49df-b09b-ba212fb065a3	IN_PROGRESS	\N	\N	\N	\N	\N
11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	ae288aec-a727-40cd-9a27-e80c1f73cfd4	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-15 19:12:59.557512+02	\N	\N	\N
139946c5-bfa1-41aa-b386-0e7fc7f06ba4	ae288aec-a727-40cd-9a27-e80c1f73cfd4	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-15 19:13:43.205449+02	\N	\N	\N
16dd4e74-1cca-4c14-b596-a05d8f0f74f0	6333123f-5e6a-4d40-aef7-58cd30f9d1e1	c28f6fd7-48b8-4c7b-b12b-023e826280e3	IN_PROGRESS	\N	\N	\N	\N	\N
d7771ee5-18d2-4e21-812e-0436e88a6f2f	fb7083a9-5d69-42c8-9b64-6c7f45f3a293	c28f6fd7-48b8-4c7b-b12b-023e826280e3	IN_PROGRESS	\N	\N	\N	\N	\N
ef9074a2-8ebf-451f-b462-d59445a21a63	8995ad68-36a2-428b-b89f-0828773a99a5	1db36b1a-5d7b-49df-b09b-ba212fb065a3	IN_PROGRESS	\N	\N	\N	\N	\N
00105457-f839-4b27-810b-3cbdd48d350f	8995ad68-36a2-428b-b89f-0828773a99a5	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-17 08:42:01.277157+02	\N	\N	\N
9944b4c0-0896-4340-9cbe-88bc1bbdc47f	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	93726cff-3138-48ed-a499-2bcb12e7a12e	IN_PROGRESS	\N	\N	\N	\N	\N
be22d7bf-642e-49ac-8f57-44a9e14dcd7e	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 14:01:48.809887+02	\N	\N	\N
02126b33-3a76-43f9-96b7-59c05f5e66fa	f6a9725f-5f42-4dce-84df-923eeaa73405	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:34:26.233763+02	\N	\N	\N
62134017-f13a-46b7-8025-ac81779b3ecf	f6a9725f-5f42-4dce-84df-923eeaa73405	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:35:21.741681+02	\N	\N	\N
5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:16:26.021759+02	\N	\N	\N
d963f2b8-26e0-4684-8d98-8e1ce8703d21	c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:17:57.486864+02	\N	\N	\N
633e27c8-5ca7-4234-95b8-7bcc2113b37f	c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105	601b52ff-163b-40ce-b62c-700cb546c3c0	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:18:17.498511+02	\N	\N	\N
048346ea-8ed0-4ceb-bfd9-da95cde11254	129654b2-e0f1-404d-8193-0e9857637d3d	c28f6fd7-48b8-4c7b-b12b-023e826280e3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 22:34:07.517474+02	\N	\N	\N
68fe6425-63a4-45d6-9769-f6c89a65ab3b	224606de-99ae-4fb6-8e48-f0368fe7208c	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:23:22.783756+02	\N	\N	\N
420e3103-d3f9-4b6f-a07c-a834296e0693	224606de-99ae-4fb6-8e48-f0368fe7208c	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:23:54.005395+02	\N	\N	\N
904dc0cf-7942-4e08-b5f1-b0f91a5c7296	cab84a21-620f-4af3-af48-e0ca03aff17a	c28f6fd7-48b8-4c7b-b12b-023e826280e3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 21:50:42.05669+02	\N	\N	\N
5bdbcd92-398b-49fd-ae01-6a7e27cc19c7	770de27a-d38f-4658-8e30-a9d28193fa71	831c3194-80eb-4e0e-a034-e6f21a2dc121	PENDING	\N	\N	\N	\N	\N
940f058f-e527-480a-a5ba-15680e78d1b5	770de27a-d38f-4658-8e30-a9d28193fa71	6d016308-d725-4dbc-9cc9-65117ebe17c7	PENDING	\N	\N	\N	\N	\N
cda070ab-a4ce-4447-8ae9-d825fe35e0ed	770de27a-d38f-4658-8e30-a9d28193fa71	c082421d-e425-483a-af25-9d0bc34d3994	PENDING	\N	\N	\N	\N	\N
749bfdeb-6549-4295-9388-b7efb730a650	770de27a-d38f-4658-8e30-a9d28193fa71	d972d97c-98f3-44a4-b466-4378ba8e4c01	PENDING	\N	\N	\N	\N	\N
344d1157-340f-458a-ba42-16f3cb57bb48	770de27a-d38f-4658-8e30-a9d28193fa71	235ad813-678e-4445-a672-bd1e81cb50ae	PENDING	\N	\N	\N	\N	\N
525eaaa3-e1c3-4cc0-a4bc-1782a38d3376	770de27a-d38f-4658-8e30-a9d28193fa71	e28853d6-01af-4b3d-ae74-bd68757707e0	PENDING	\N	\N	\N	\N	\N
630c7976-40eb-4023-803c-15ee964c941e	770de27a-d38f-4658-8e30-a9d28193fa71	5a1d9165-2f2c-4631-8172-3bbcf8872f34	PENDING	\N	\N	\N	\N	\N
730e51e3-ad2e-45be-946f-89b204b770e9	770de27a-d38f-4658-8e30-a9d28193fa71	5590d039-5666-4269-b9f5-f944e12c4e08	PENDING	\N	\N	\N	\N	\N
5126843d-20a3-4e3e-8939-c7aa9c9677ce	770de27a-d38f-4658-8e30-a9d28193fa71	bfa0ee7c-6854-458e-93e4-be897eff9cee	PENDING	\N	\N	\N	\N	\N
91364b85-cfe5-4de6-a059-bff50dd92e89	770de27a-d38f-4658-8e30-a9d28193fa71	77ada893-48a4-4f71-9934-aa472119e528	PENDING	\N	\N	\N	\N	\N
6c482666-3e83-4eb2-87af-7104ba667d97	770de27a-d38f-4658-8e30-a9d28193fa71	b20835ea-defa-4600-afb1-127bd1ea1164	PENDING	\N	\N	\N	\N	\N
d69e2d6c-cdfb-493a-9b20-6a8880506043	770de27a-d38f-4658-8e30-a9d28193fa71	c96306bb-557e-4348-bfde-079c4c94f573	PENDING	\N	\N	\N	\N	\N
104534d7-5156-4989-bd0f-a33dbc4b7eb0	770de27a-d38f-4658-8e30-a9d28193fa71	fe53c635-3b91-4844-8ee9-8cb20a14ebf7	PENDING	\N	\N	\N	\N	\N
40f6e44e-62d9-4061-874c-dcc19ac755d0	770de27a-d38f-4658-8e30-a9d28193fa71	e6550d3c-3b88-4d84-812c-cb63ecb6f312	PENDING	\N	\N	\N	\N	\N
bd15ec4b-0cdc-4ece-b3c4-6c04898ed7a4	770de27a-d38f-4658-8e30-a9d28193fa71	1015d2e2-75b7-41df-ad71-c59c056434ea	PENDING	\N	\N	\N	\N	\N
4c760634-d5b8-4242-ada1-c064fa80311e	770de27a-d38f-4658-8e30-a9d28193fa71	a07c8160-ac4f-4006-ab59-9498790c9625	PENDING	\N	\N	\N	\N	\N
5532a87f-7bee-40f4-b25e-d4b69a9ee41e	770de27a-d38f-4658-8e30-a9d28193fa71	e1243a13-61df-44b2-9057-89dcd11dcf9c	PENDING	\N	\N	\N	\N	\N
fc7559dc-9b9e-48a6-8dd8-62f89faa5605	770de27a-d38f-4658-8e30-a9d28193fa71	1509fb90-2ba5-4b6d-a372-fe61286dffc3	PENDING	\N	\N	\N	\N	\N
c8eb24d4-3fa2-4854-9b66-c172b255fa5d	770de27a-d38f-4658-8e30-a9d28193fa71	edb19431-c4fa-4da1-a565-6c1555f58f93	PENDING	\N	\N	\N	\N	\N
a592080a-afb2-4467-8094-cbd9c4f76a21	770de27a-d38f-4658-8e30-a9d28193fa71	272ddf32-7c7f-437f-81f5-bf3ef2cb1949	PENDING	\N	\N	\N	\N	\N
4a8a6dc6-b998-4aa7-9b62-e2218996592b	770de27a-d38f-4658-8e30-a9d28193fa71	336eb9e5-200e-4e9d-88d0-c29baf415b0d	PENDING	\N	\N	\N	\N	\N
9d1213b2-6519-42cc-b6e5-3604fe61f87a	770de27a-d38f-4658-8e30-a9d28193fa71	d3916ecb-da41-48f3-97cc-ca7047cc2566	PENDING	\N	\N	\N	\N	\N
9938c1db-a1fc-4ba5-bc85-72a455aa50d2	770de27a-d38f-4658-8e30-a9d28193fa71	c857774b-dcc4-4644-904e-579b05b189cb	PENDING	\N	\N	\N	\N	\N
3c52acb7-a9e0-476d-a90d-26f1327de739	770de27a-d38f-4658-8e30-a9d28193fa71	5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	PENDING	\N	\N	\N	\N	\N
4060ea67-d475-4102-95cc-b44e26e90221	770de27a-d38f-4658-8e30-a9d28193fa71	0f249e92-0699-43cc-a19d-2b547b1659de	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 22:45:46.311231+02	\N	\N	\N
a47e0016-976c-461c-9dac-67ba2d08ac24	770de27a-d38f-4658-8e30-a9d28193fa71	98e51e44-8587-429f-afc9-d3dd6ff7cac2	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:50:25.330703+02	\N	\N	\N
bf9c0f1f-d438-4391-b650-f3755f0a1941	770de27a-d38f-4658-8e30-a9d28193fa71	4f9c230a-af95-4373-9b99-fb119172edf5	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:50:42.280575+02	\N	\N	\N
d2515dfd-e9d8-49f9-8d84-e9e3cb5d0cc8	770de27a-d38f-4658-8e30-a9d28193fa71	acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	IN_PROGRESS	\N	\N	\N	\N	\N
a37fbaa0-4347-417e-8873-957686e23ce3	76b62f94-7025-4116-b42c-52704cefff0e	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:57:39.807299+02	\N	\N	\N
eec31f4a-7f57-4131-8026-05c1b2c8e368	76b62f94-7025-4116-b42c-52704cefff0e	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:58:01.368349+02	\N	\N	\N
06ea8fe9-53ce-4cef-baf4-1831dab46f39	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	601b52ff-163b-40ce-b62c-700cb546c3c0	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:26:42.261096+02	\N	\N	\N
0ce8602c-a6f8-4805-aec8-27a715bd5153	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:27:01.444738+02	\N	\N	\N
359797d8-91b1-49da-aca3-37739ae99cad	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:27:48.855668+02	\N	\N	\N
225835b3-c25b-408c-bb1c-87acbe76c668	fa5f2978-b941-41c5-8380-5d57ee92be3a	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:35:21.667132+02	\N	\N	\N
ece87da3-06a9-4b2b-a087-c4e3a362aa85	fa5f2978-b941-41c5-8380-5d57ee92be3a	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:35:32.575466+02	\N	\N	\N
02625e8d-9e0d-4873-9add-f8b9af9624e8	68e7c6ff-2453-490c-b86d-b1979aefbf9d	601b52ff-163b-40ce-b62c-700cb546c3c0	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:16:13.689197+02	\N	\N	\N
fb3f2525-6df4-41c8-b02c-7bef194e7867	68e7c6ff-2453-490c-b86d-b1979aefbf9d	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:16:21.690751+02	\N	\N	\N
83c587a9-11c7-4784-acd1-b8581c95588e	68e7c6ff-2453-490c-b86d-b1979aefbf9d	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:16:31.061104+02	\N	\N	\N
f632ef1b-67df-414d-9c72-1e7318c898ed	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 19:49:12.823859+02	\N	\N	\N
a934b582-4731-4714-861d-8458f5c87f64	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 21:42:38.07458+02	\N	\N	\N
c7b453f9-f4a1-4c92-88eb-db46d9bd503f	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	601b52ff-163b-40ce-b62c-700cb546c3c0	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 21:43:29.954191+02	\N	\N	\N
3bc70eb7-1d33-47cf-9115-f114a4130d7f	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	47d610bf-91b1-49f1-9c61-ddc41dfcf425	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:04:09.877491+02	\N	\N	\N
98a18692-d7eb-4f41-b941-5995ed236831	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	93726cff-3138-48ed-a499-2bcb12e7a12e	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 12:51:32.993057+02	\N	\N	\N
9b080454-6450-48ac-a06b-ced6a518bed3	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	1db36b1a-5d7b-49df-b09b-ba212fb065a3	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 15:06:33.545544+02	\N	\N	\N
621a7a98-a009-4f12-a7d6-2008b8e968ff	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	aadc3878-b0f7-4649-b316-6c2adc90763b	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:06:09.572508+02	\N	\N	\N
11257dc0-220e-4e10-aa0c-9965c04ac629	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	93726cff-3138-48ed-a499-2bcb12e7a12e	PENDING	\N	\N	\N	\N	\N
da912ce5-9b66-4c10-ab6e-0ab61c377a06	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	1db36b1a-5d7b-49df-b09b-ba212fb065a3	IN_PROGRESS	\N	\N	\N	\N	\N
27907792-4164-43c4-aa7c-6446d509743a	7162d594-3a2f-4985-9019-dcad712ba7a3	1db36b1a-5d7b-49df-b09b-ba212fb065a3	PENDING	\N	\N	\N	\N	\N
3fc29e26-0572-415c-9b4e-a69a4769260b	7162d594-3a2f-4985-9019-dcad712ba7a3	93726cff-3138-48ed-a499-2bcb12e7a12e	PENDING	\N	\N	\N	\N	\N
52fb272f-0005-4b90-9184-b082e0cbe0ff	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	455c9200-859a-4024-a11c-88161160f717	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:10:20.449203+02	\N	\N	\N
083bd68b-521f-4a52-88d4-b5dcb40ed003	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	2eb72bfc-4949-4e76-a7d8-81436bcabf11	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:13:49.183736+02	\N	\N	\N
77c6d6aa-a2cc-4a08-8da1-01aa7166163a	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	8ec5a4e8-16c7-42f7-9812-1ba653782100	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:15:16.910476+02	\N	\N	\N
37b416ba-106b-493b-8153-57de70bde11b	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	9ccefdde-180a-4998-aa38-e8a11f49100c	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:16:11.518398+02	\N	\N	\N
e169f33a-1198-44d8-b49d-7bab4e74d3f4	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:18:35.124431+02	\N	\N	\N
ecfaaeb4-1522-42f1-8800-63173f081f43	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	767595cb-223a-4b4a-b580-54e1ea732738	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:19:12.533769+02	\N	\N	\N
640b34e0-1514-4a50-87e5-6d7ed4aabe85	f5aa320e-2452-4e65-bcee-ae7f432a1851	945f500f-3e91-449b-acd8-b85bb84043da	PENDING	\N	\N	\N	\N	\N
f6c93192-915f-4209-9a2c-7e291749f789	f5aa320e-2452-4e65-bcee-ae7f432a1851	94d7d962-a032-494d-939c-a2b4ba4034e2	PENDING	\N	\N	\N	\N	\N
02a7b554-38a6-4eb6-b5de-3c630f2f34f0	f5aa320e-2452-4e65-bcee-ae7f432a1851	e4c0e5c3-249a-403f-8133-bf28e32eff53	PENDING	\N	\N	\N	\N	\N
1260907e-5ef1-4c75-82cd-264244e2f9a7	f5aa320e-2452-4e65-bcee-ae7f432a1851	e54f605e-b0b8-4e50-953a-1744c669038f	PENDING	\N	\N	\N	\N	\N
42118c0a-95be-4dcd-b3f3-a095cbd507ab	f5aa320e-2452-4e65-bcee-ae7f432a1851	027e2b6b-09af-43d2-a257-fd010be89517	PENDING	\N	\N	\N	\N	\N
11259283-0830-497d-82a6-c2026fe9d622	f5aa320e-2452-4e65-bcee-ae7f432a1851	33a83415-49ba-4192-a686-89a560baa8b9	PENDING	\N	\N	\N	\N	\N
\.


--
-- Data for Name: checklist_instance_subitems; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_instance_subitems (id, instance_item_id, title, description, item_type, is_required, status, completed_by, completed_at, skipped_reason, failure_reason, severity, sort_order, created_at) FROM stdin;
d2e7c991-487b-4d63-9984-25e7d8ff035d	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-14 18:17:47.112906+02
b33aaac3-f7e0-4e5f-adec-b31e46abe778	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-14 18:17:47.112906+02
d9ca8399-662a-4483-b686-c1520975aee3	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-14 18:17:47.112906+02
8e87fc07-e488-4afe-9a26-3f9ae0828da9	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-14 18:17:47.112906+02
863cfa0f-020d-499e-adf7-e9a81bdbd13a	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	Verify no pending/failed payments require action		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-14 18:17:47.112906+02
e484960f-ce6a-4b53-8e77-3fb2baea4bde	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-02-14 18:17:47.112906+02
0cec1a9f-31ae-4d14-926a-4a27ff83832d	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-15 03:30:13.725378+02
18704d1a-4d57-4a7d-b0b8-bf45b61553dc	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-15 03:30:13.725378+02
2c384cce-6a73-4665-ad2d-72a9dc2eee94	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-15 03:30:13.725378+02
fc34aa0a-82e7-4706-9e5a-5182abc7098d	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-15 03:30:13.725378+02
ad66f7b5-6a95-4eea-a0ee-e187b3b8a280	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	Verify no pending/failed payments require action		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-15 03:30:13.725378+02
6e75c2e0-bcd5-48ff-b264-cbbff13fd768	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-02-15 03:30:13.725378+02
68933d82-aa7b-4982-b5ba-b258387a7ae6	f6c93192-915f-4209-9a2c-7e291749f789	Pay attention ARMAS emails for timeouts notifications		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-25 15:28:26.341594+02
6906d834-9f5b-4305-a7b3-a2316a9622a8	ef9074a2-8ebf-451f-b462-d59445a21a63	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-16 13:55:55.420621+02
8af55a16-bafe-490d-a754-c674ce81f63b	ef9074a2-8ebf-451f-b462-d59445a21a63	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-16 13:55:55.420621+02
895ec51b-5ae4-425e-a04e-3b280a4db307	ef9074a2-8ebf-451f-b462-d59445a21a63	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-16 13:55:55.420621+02
45d31448-43bb-4d2c-96e4-10e9f1b7870d	ef9074a2-8ebf-451f-b462-d59445a21a63	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-16 13:55:55.420621+02
d93a147b-ec8b-406b-bcaa-ad948d6c3935	ef9074a2-8ebf-451f-b462-d59445a21a63	Verify no pending/failed payments require action		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-16 13:55:55.420621+02
499e2dd0-8cfa-426c-b2cf-71cf2f8487ed	ef9074a2-8ebf-451f-b462-d59445a21a63	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-02-16 13:55:55.420621+02
d4188878-50ce-489b-a02a-6bfafbe942eb	d7771ee5-18d2-4e21-812e-0436e88a6f2f	Run the End Of Day process and confirm successful completion		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-16 13:56:38.214962+02
819288fa-6439-4f9e-8cda-caa31454d3f3	d7771ee5-18d2-4e21-812e-0436e88a6f2f	Run the End Of Day process and confirm successful completion		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-16 13:56:38.214962+02
cdd0f199-9804-4784-bfac-7cb73efc9431	16dd4e74-1cca-4c14-b596-a05d8f0f74f0	Run the End Of Day process and confirm successful completion		ROUTINE	t	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 13:04:22.2421+02	\N	\N	1	0	2026-02-15 19:26:46.287366+02
ecf9bdba-bca3-464b-b3eb-8ea953e7dc03	16dd4e74-1cca-4c14-b596-a05d8f0f74f0	Run the End Of Day process and confirm successful completion		ROUTINE	t	IN_PROGRESS	\N	\N	\N	\N	1	1	2026-02-15 19:26:46.287366+02
2cf929ca-5cf1-45f1-8a25-1985c5f107a6	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 10:20:08.215323+02	\N	\N	1	0	2026-02-17 13:20:27.229941+02
4f2f6328-cf55-4989-8c7b-6646d6e173e2	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 12:07:12.001101+02	\N	\N	1	1	2026-02-17 13:20:27.229941+02
2d55d414-046f-43d1-b8ab-0e4b8ec3e607	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 12:07:28.735373+02	\N	\N	1	2	2026-02-17 13:20:27.229941+02
bd35eafd-10ea-4ae0-845b-355707a97c2d	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 12:29:38.799715+02	\N	\N	1	3	2026-02-17 13:20:27.229941+02
44019edf-2a80-439d-8199-08ac84c37107	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	Verify no pending/failed payments require action		ROUTINE	t	SKIPPED	\N	\N	This action requires assessment by the Treasury team. Problem  is only recognized and attended to when treasury points it out.	\N	1	4	2026-02-17 13:20:27.229941+02
170b9115-e896-4960-8ff2-71379987ee38	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	FAILED	\N	\N	\N	System administrator denied access to Live Schema. Requesting access to Disaster Recovery Schema.	1	5	2026-02-17 13:20:27.229941+02
236745da-4c6f-4f98-a7c3-f427f01fd880	02126b33-3a76-43f9-96b7-59c05f5e66fa	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:31:53.714057+02	\N	\N	1	0	2026-02-18 14:30:36.649411+02
92569b27-7543-4a01-b7a6-4f2968ec5aea	02126b33-3a76-43f9-96b7-59c05f5e66fa	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:33:19.329692+02	\N	\N	1	1	2026-02-18 14:30:36.649411+02
1c478dfa-4ffe-4dc9-b732-0dc95eba4e67	02126b33-3a76-43f9-96b7-59c05f5e66fa	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:33:40.134388+02	\N	\N	1	3	2026-02-18 14:30:36.649411+02
ac426a5a-180c-488b-a8ac-7d4cc2f13e7d	02126b33-3a76-43f9-96b7-59c05f5e66fa	Verify no pending/failed payments require action		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:33:53.631889+02	\N	\N	1	4	2026-02-18 14:30:36.649411+02
dd3d28e4-9a22-437d-ab36-abb4b5e73c01	02126b33-3a76-43f9-96b7-59c05f5e66fa	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:33:58.550148+02	\N	\N	1	5	2026-02-18 14:30:36.649411+02
244ac4ba-1469-4f7e-97a4-3242686f3238	02126b33-3a76-43f9-96b7-59c05f5e66fa	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:34:14.423465+02	\N	\N	1	2	2026-02-18 14:30:36.649411+02
7c8a84b7-4715-4c93-b8ce-6f5c5a4f9d93	048346ea-8ed0-4ceb-bfd9-da95cde11254	Run the End Of Day process and confirm successful completion		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 16:01:58.858937+02	\N	\N	1	0	2026-02-18 14:37:36.279759+02
3fa2c67e-b5b2-40b2-9fba-6f1572ed0935	048346ea-8ed0-4ceb-bfd9-da95cde11254	Run the End Of Day process and confirm successful completion		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 16:02:03.391606+02	\N	\N	1	1	2026-02-18 14:37:36.279759+02
4a5927a3-e8a3-49ab-a551-15fc9eafbd0b	68fe6425-63a4-45d6-9769-f6c89a65ab3b	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 09:21:57.986858+02	\N	\N	1	1	2026-02-19 09:19:43.087971+02
194836d4-4e6d-41a8-948b-35b621e3cb53	68fe6425-63a4-45d6-9769-f6c89a65ab3b	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 09:22:15.150473+02	\N	\N	1	2	2026-02-19 09:19:43.087971+02
35012a82-0f85-40a6-a32e-484ef638aa0a	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	Run the End Of Day process and confirm successful completion		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 21:26:40.370709+02	\N	\N	1	0	2026-02-17 14:26:49.35053+02
2d73bcbc-a676-4284-acb1-c9a63961ae02	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	Run the End Of Day process and confirm successful completion		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 21:27:22.695583+02	\N	\N	1	1	2026-02-17 14:26:49.35053+02
61df491c-4b4f-4c69-a406-0dd24dce4162	f6c93192-915f-4209-9a2c-7e291749f789	Check Uptime status on Grafana (SAF QUEUE)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-25 15:28:26.341594+02
e3faac40-49a4-411b-be57-9b6b7a5d30bc	68fe6425-63a4-45d6-9769-f6c89a65ab3b	Verify no pending/failed payments require action		ROUTINE	t	SKIPPED	\N	\N	Requires treasury inspection	\N	1	4	2026-02-19 09:19:43.087971+02
099005dd-4b96-48ab-a801-366fa72e5025	68fe6425-63a4-45d6-9769-f6c89a65ab3b	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 09:21:42.916995+02	\N	\N	1	0	2026-02-19 09:19:43.087971+02
3731a3ec-deca-4f0e-9e81-7a1d9e67b77c	68fe6425-63a4-45d6-9769-f6c89a65ab3b	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:22:51.764879+02	\N	\N	1	5	2026-02-19 09:19:43.087971+02
428a42d5-8aec-4f61-b919-7ef6d7d16175	a37fbaa0-4347-417e-8873-957686e23ce3	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 12:29:00.722293+02	\N	\N	1	0	2026-02-20 12:26:45.327905+02
7abbbbe5-4387-4af2-a76d-542956b41a44	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	Run EndOfDay		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:15:31.93147+02	\N	\N	1	0	2026-02-19 16:14:32.525805+02
5481509a-3b79-4e87-8466-af99c78bef18	a37fbaa0-4347-417e-8873-957686e23ce3	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:55:16.487179+02	\N	\N	1	1	2026-02-20 12:26:45.327905+02
6e93c754-f2e3-4572-b69e-8ab8a079d305	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	Run StartOfDay		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:15:43.548006+02	\N	\N	1	1	2026-02-19 16:14:32.525805+02
789a0a9b-33f9-4cdf-a5e3-bbf3236e8808	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	Test Branch signin		INFORMATIONAL	f	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:15:55.646859+02	\N	\N	1	2	2026-02-19 16:14:32.525805+02
5afc3d8d-52da-4610-a163-6cf5c9a37ed1	a37fbaa0-4347-417e-8873-957686e23ce3	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:56:46.540379+02	\N	\N	1	2	2026-02-20 12:26:45.327905+02
17193cf5-6f32-4294-9335-0bc4f0521432	d963f2b8-26e0-4684-8d98-8e1ce8703d21	Run IDC Pre-EOD-Backup		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:16:48.208838+02	\N	\N	1	0	2026-02-19 16:14:32.525805+02
fc83b722-0beb-4128-ad78-8e52cb0df57d	d963f2b8-26e0-4684-8d98-8e1ce8703d21	Run TREASURY EndOfDay		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:16:59.941256+02	\N	\N	1	1	2026-02-19 16:14:32.525805+02
730ce50e-619a-4a1c-aae5-3d9b0f7f5503	a37fbaa0-4347-417e-8873-957686e23ce3	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:56:57.459943+02	\N	\N	1	3	2026-02-20 12:26:45.327905+02
3198de4f-f7b1-4bd9-bea3-20c7366503d1	d963f2b8-26e0-4684-8d98-8e1ce8703d21	Run IDC EndOfDay		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:17:10.806838+02	\N	\N	1	2	2026-02-19 16:14:32.525805+02
826a72d6-73c6-4e0c-bb09-0d3ac6e541cb	d963f2b8-26e0-4684-8d98-8e1ce8703d21	Run COLLECT EndOfDay		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:17:21.667845+02	\N	\N	1	3	2026-02-19 16:14:32.525805+02
60c80df7-12c4-4d51-af2a-dff929c0c3d5	a37fbaa0-4347-417e-8873-957686e23ce3	Verify no pending/failed payments require action		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:57:16.89064+02	\N	\N	1	4	2026-02-20 12:26:45.327905+02
e3613d23-9d47-429d-873f-dc60c7d4534f	d963f2b8-26e0-4684-8d98-8e1ce8703d21	Run IDC StartOfDay		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:17:34.079848+02	\N	\N	1	4	2026-02-19 16:14:32.525805+02
c3ced5d8-2cdb-4dd2-ac13-fa8974533f35	d963f2b8-26e0-4684-8d98-8e1ce8703d21	Run IDC Post-EOD Backup		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 16:17:44.498262+02	\N	\N	1	5	2026-02-19 16:14:32.525805+02
e9dcc44d-81e4-4256-b857-3b3afdf75a75	a37fbaa0-4347-417e-8873-957686e23ce3	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:57:28.498695+02	\N	\N	1	5	2026-02-20 12:26:45.327905+02
4fa47dca-c1e2-4c0e-ba1d-58e7d67c432a	68fe6425-63a4-45d6-9769-f6c89a65ab3b	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:21:44.441274+02	\N	\N	1	3	2026-02-19 09:19:43.087971+02
b8e44af0-15e5-409d-80ad-14db8340b5ae	0ce8602c-a6f8-4805-aec8-27a715bd5153	Run EndOfDay		ROUTINE	t	FAILED	\N	\N	\N	Wqweqrwawet	1	0	2026-02-20 14:59:18.491748+02
589abb42-b7b5-4f76-b1b6-c34e7a1bef08	0ce8602c-a6f8-4805-aec8-27a715bd5153	Run StartOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 15:00:27.734979+02	\N	\N	1	1	2026-02-20 14:59:18.491748+02
ca2b82e1-fd54-4623-8884-fc3032944081	0ce8602c-a6f8-4805-aec8-27a715bd5153	Test Branch signin		INFORMATIONAL	f	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 15:00:39.283209+02	\N	\N	1	2	2026-02-20 14:59:18.491748+02
7a1a31eb-7275-4731-b536-af2d0d8dacc4	359797d8-91b1-49da-aca3-37739ae99cad	Run IDC Pre-EOD-Backup		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 15:01:00.55238+02	\N	\N	1	0	2026-02-20 14:59:18.491748+02
beba9427-0911-4590-8ce2-b12400e067b2	359797d8-91b1-49da-aca3-37739ae99cad	Run TREASURY EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:05:38.004166+02	\N	\N	1	1	2026-02-20 14:59:18.491748+02
ca33bf54-e813-4049-a911-3853164a2614	359797d8-91b1-49da-aca3-37739ae99cad	Run IDC EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:06:01.951184+02	\N	\N	1	2	2026-02-20 14:59:18.491748+02
2e93f00d-effb-4703-907c-b964dddfc23d	359797d8-91b1-49da-aca3-37739ae99cad	Run COLLECT EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:06:28.30498+02	\N	\N	1	3	2026-02-20 14:59:18.491748+02
05bbfd5f-a31c-42bd-939e-0b49b459b8db	359797d8-91b1-49da-aca3-37739ae99cad	Run IDC StartOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:07:11.941473+02	\N	\N	1	4	2026-02-20 14:59:18.491748+02
c2b1f50d-198a-4b8a-8bca-5655aa2a6eb0	359797d8-91b1-49da-aca3-37739ae99cad	Run IDC Post-EOD Backup		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:25:18.707415+02	\N	\N	1	5	2026-02-20 14:59:18.491748+02
b8e93f04-ba45-461d-8ffe-a06468f549ce	ece87da3-06a9-4b2b-a087-c4e3a362aa85	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:28:55.27142+02	\N	\N	1	0	2026-02-21 13:28:12.10782+02
7a2d33b5-c1b3-4861-b8f4-7c5041b8dafd	ece87da3-06a9-4b2b-a087-c4e3a362aa85	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:29:07.515719+02	\N	\N	1	1	2026-02-21 13:28:12.10782+02
cc8bcaf0-e54c-4867-9255-446867cf54d4	ece87da3-06a9-4b2b-a087-c4e3a362aa85	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:29:18.41958+02	\N	\N	1	2	2026-02-21 13:28:12.10782+02
2b39cdbe-9c06-43bf-82bd-42861135e5a7	ece87da3-06a9-4b2b-a087-c4e3a362aa85	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-21 13:30:38.406103+02	\N	\N	1	3	2026-02-21 13:28:12.10782+02
f6556d5d-7b94-47d4-bb6c-c49c9eaae75b	ece87da3-06a9-4b2b-a087-c4e3a362aa85	Verify no pending/failed payments require action		ROUTINE	t	SKIPPED	\N	\N	Treasury to look into it... we did not have access the system to see payment settlement. as such, we await treasury confirmation on payment settlement	\N	1	4	2026-02-21 13:28:12.10782+02
9d6f7ec4-90be-4b4b-ac51-4c8068310df9	ece87da3-06a9-4b2b-a087-c4e3a362aa85	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	FAILED	\N	\N	\N	We do not have access to live db. DBAs to assist	1	5	2026-02-21 13:28:12.10782+02
6fa3ee40-0ffb-4d2f-b08a-3d2f80efdea8	83c587a9-11c7-4784-acd1-b8581c95588e	Run EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 16:22:13.191115+02	\N	\N	1	0	2026-02-21 16:04:16.179554+02
64d4e79f-f732-4e0e-9e53-56c9d32a645b	83c587a9-11c7-4784-acd1-b8581c95588e	Run StartOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 15:12:46.634956+02	\N	\N	1	1	2026-02-21 16:04:16.179554+02
352b07a6-4dfa-4957-ac92-69c6e0533e8f	83c587a9-11c7-4784-acd1-b8581c95588e	Test Branch signin		INFORMATIONAL	f	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:13:34.580951+02	\N	\N	1	2	2026-02-21 16:04:16.179554+02
9801b203-acf6-4361-8fb6-e69e4523e14a	fb3f2525-6df4-41c8-b02c-7bef194e7867	Run IDC Pre-EOD-Backup		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:14:17.680808+02	\N	\N	1	0	2026-02-21 16:04:16.179554+02
30b2265b-4c95-4629-8302-fe1f24a83411	fb3f2525-6df4-41c8-b02c-7bef194e7867	Run TREASURY EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:14:28.987018+02	\N	\N	1	1	2026-02-21 16:04:16.179554+02
db1cb35e-ff3e-4505-b844-db7231024edb	fb3f2525-6df4-41c8-b02c-7bef194e7867	Run IDC EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:14:38.954799+02	\N	\N	1	2	2026-02-21 16:04:16.179554+02
5592de13-1afd-460b-97d1-a4c73504c4b2	fb3f2525-6df4-41c8-b02c-7bef194e7867	Run COLLECT EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:14:52.793318+02	\N	\N	1	3	2026-02-21 16:04:16.179554+02
1db10ce2-a5ef-42bd-8e85-7956274f03c9	fb3f2525-6df4-41c8-b02c-7bef194e7867	Run IDC StartOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:15:06.269241+02	\N	\N	1	4	2026-02-21 16:04:16.179554+02
39a6e153-083f-4e33-be7b-141844779aa1	fb3f2525-6df4-41c8-b02c-7bef194e7867	Run IDC Post-EOD Backup		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:15:37.830976+02	\N	\N	1	5	2026-02-21 16:04:16.179554+02
5e9e7443-e11a-44c1-bfc9-2e28c08b91aa	f632ef1b-67df-414d-9c72-1e7318c898ed	Run StartOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 18:05:11.321004+02	\N	\N	1	1	2026-02-22 17:50:31.270467+02
e6c0dbb7-ba82-4408-a56c-4ba48edced64	f632ef1b-67df-414d-9c72-1e7318c898ed	Test Branch signin		INFORMATIONAL	f	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 18:05:25.083417+02	\N	\N	1	2	2026-02-22 17:50:31.270467+02
b8134060-0f80-4700-9f4d-b02827a4684b	f6c93192-915f-4209-9a2c-7e291749f789	Send Communication in relevant Groups if there are exceptions		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-25 15:28:26.341594+02
c55d4656-3156-414a-a099-5a2ebf2d23c7	02a7b554-38a6-4eb6-b5de-3c630f2f34f0	Check Mobile Banking Services Uptime status by Performing Balance Enquiry		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-25 15:28:26.341594+02
4466760a-867a-4cbb-b8d7-50d7176c240e	02a7b554-38a6-4eb6-b5de-3c630f2f34f0	Communicate in Relevant Groups if there are any Issues		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-25 15:28:26.341594+02
34721e0b-ccec-4a87-af7c-7170324096b8	02a7b554-38a6-4eb6-b5de-3c630f2f34f0	Check if Internet Banking Platforms are Up (DEB both Corporate and Retail)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-25 15:28:26.341594+02
6e5560d6-6c57-4761-81c7-5c72e5d11fc9	1260907e-5ef1-4c75-82cd-264244e2f9a7	Run EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-25 15:28:26.341594+02
f6488078-0904-4dfe-bdc8-c688c5fbeea3	a934b582-4731-4714-861d-8458f5c87f64	Run IDC Pre-EOD-Backup		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 18:14:08.190725+02	\N	\N	1	0	2026-02-22 17:50:31.270467+02
1609eb23-96f5-4fe0-95b5-462e30e4ec78	f632ef1b-67df-414d-9c72-1e7318c898ed	Run EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 18:05:00.423875+02	\N	\N	1	0	2026-02-22 17:50:31.270467+02
b8aed66c-ef90-42bf-95a8-fea305de61e0	1260907e-5ef1-4c75-82cd-264244e2f9a7	Run StartOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-25 15:28:26.341594+02
31f732c5-3f0c-4e4d-931a-fe36c15ab7f8	42118c0a-95be-4dcd-b3f3-a095cbd507ab	Run IDC Pre-EOD-Backup		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-25 15:28:26.341594+02
048c01ff-ed3f-4b37-9297-38d3ed52f613	a934b582-4731-4714-861d-8458f5c87f64	Run TREASURY EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 18:34:40.434648+02	\N	\N	1	1	2026-02-22 17:50:31.270467+02
e261691a-e303-4422-bc80-dc13940e6362	42118c0a-95be-4dcd-b3f3-a095cbd507ab	Run TREASURY EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-25 15:28:26.341594+02
d4fbc8e8-65a2-4d87-800f-7dc14cff30ea	a934b582-4731-4714-861d-8458f5c87f64	Run IDC EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 19:05:26.752573+02	\N	\N	1	2	2026-02-22 17:50:31.270467+02
68b0585f-79c5-4b7f-950b-95f5286264a3	42118c0a-95be-4dcd-b3f3-a095cbd507ab	Run IDC EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-25 15:28:26.341594+02
e91e46d7-4ca0-474c-b965-abdb2213ffec	a934b582-4731-4714-861d-8458f5c87f64	Run COLLECT EndOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 19:14:26.242995+02	\N	\N	1	3	2026-02-22 17:50:31.270467+02
5580e9e5-1515-47e2-912c-c2a8600004e6	42118c0a-95be-4dcd-b3f3-a095cbd507ab	Run COLLECT EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-25 15:28:26.341594+02
0e111b84-2221-4afe-b2fb-f9e7723cfad3	a934b582-4731-4714-861d-8458f5c87f64	Run IDC StartOfDay		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 20:04:24.680434+02	\N	\N	1	4	2026-02-22 17:50:31.270467+02
51083764-aa12-4ba1-a570-c2f2a9a2101b	42118c0a-95be-4dcd-b3f3-a095cbd507ab	Run IDC StartOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-25 15:28:26.341594+02
66afa87a-124c-4600-8a8d-42ba29dfdc39	a934b582-4731-4714-861d-8458f5c87f64	Run IDC Post-EOD Backup		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 21:41:55.741099+02	\N	\N	1	5	2026-02-22 17:50:31.270467+02
7927780a-2f77-46ff-b9ca-aa47b67b6383	42118c0a-95be-4dcd-b3f3-a095cbd507ab	Run IDC Post-EOD Backup		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-02-25 15:28:26.341594+02
db0dc1f0-3801-4ae9-a91b-e23c864d59f2	61454a83-67fa-4113-9de5-f0e26d8df90a	Check if the RTGS acceleration is Disabled.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-26 11:51:31.005471+02
60b4ffbc-87f5-44d8-b969-a063217ce603	61454a83-67fa-4113-9de5-f0e26d8df90a	Ensure Outgoing RTGS payments are accumulating in output folders.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-02-26 11:51:31.005471+02
b54381b0-672d-49cd-9ad2-ecf96251588d	61454a83-67fa-4113-9de5-f0e26d8df90a	Ensure Incoming RTGS payments are not populating in incoming folders.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	6	2026-02-26 11:51:31.005471+02
bf5c048c-2028-4235-8ae3-3aede07b691d	396f7707-8180-4e87-b161-c4c6dab2dd4b	Check the Grafana monitor for AFC intellect uptime status		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 11:51:31.005471+02
01ea2d7e-a30c-4090-8524-55fea73b8730	9b080454-6450-48ac-a06b-ced6a518bed3	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 10:53:24.67179+02	\N	\N	1	0	2026-02-23 10:52:03.125852+02
7cdd17f3-7600-4341-87a0-3835277d9b9c	396f7707-8180-4e87-b161-c4c6dab2dd4b	Report any exceptions on AFC Intellect Node (SAF Queue)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 11:51:31.005471+02
47ce4940-71a7-45c3-9019-af74b461e7ca	9b080454-6450-48ac-a06b-ced6a518bed3	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 11:11:52.291499+02	\N	\N	1	1	2026-02-23 10:52:03.125852+02
50bb8473-e028-419c-8bd2-4682d00254e0	396f7707-8180-4e87-b161-c4c6dab2dd4b	Attend to ATM uptime status and post screenshots in ATM Groups.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 11:51:31.005471+02
b90fb24b-90c4-44bc-a54e-4977ebd8b18f	9b080454-6450-48ac-a06b-ced6a518bed3	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 11:15:49.914465+02	\N	\N	1	2	2026-02-23 10:52:03.125852+02
8c78c12d-8253-4064-8948-4edef6c33150	396f7707-8180-4e87-b161-c4c6dab2dd4b	Check if Postilion portal is available.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-26 11:51:31.005471+02
544c63dc-e70a-4182-8c01-47b2867426e3	9b080454-6450-48ac-a06b-ced6a518bed3	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 11:40:24.966073+02	\N	\N	1	3	2026-02-23 10:52:03.125852+02
00c42d4f-574e-40e3-a0d2-4ca4be9e0efd	396f7707-8180-4e87-b161-c4c6dab2dd4b	Pay attention to notifications from ARMAS.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-26 11:51:31.005471+02
e9471a88-e8d7-46a7-a2aa-c3e87a480329	9b080454-6450-48ac-a06b-ced6a518bed3	Verify no pending/failed payments require action		ROUTINE	t	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 11:45:18.779208+02	\N	\N	1	4	2026-02-23 10:52:03.125852+02
68119e21-f58a-41a8-ae30-6602a4ea7ff4	e1b0712f-5046-4ecd-a3b8-936911166b46	Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 11:51:31.005471+02
d8596197-e933-428b-9f6a-b7e15c5e4191	9b080454-6450-48ac-a06b-ced6a518bed3	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 11:51:55.002449+02	\N	\N	1	5	2026-02-23 10:52:03.125852+02
a45ed6c9-1d6a-4057-b1ba-c5dcfaa04402	e1b0712f-5046-4ecd-a3b8-936911166b46	Confirm Billers are up and running. (0.62)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 11:51:31.005471+02
926f7993-1852-4075-902f-cbe3ab9333f1	e1b0712f-5046-4ecd-a3b8-936911166b46	Check and ensure Wallet Services and Digi-Loans Services are functioning.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 11:51:31.005471+02
8d841f79-bf1e-4bc9-9462-ef6995c1042f	e1b0712f-5046-4ecd-a3b8-936911166b46	Monitor Internet Banking & DigiPay.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-26 11:51:31.005471+02
0ce96a55-4f5c-411b-8721-d2c7686e78c8	da912ce5-9b66-4c10-ab6e-0ab61c377a06	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-01-01 00:00:00+02
d3d06015-150e-46be-8b26-bb2ea7f34c33	da912ce5-9b66-4c10-ab6e-0ab61c377a06	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-01-01 00:00:00+02
b8f68aaf-a67c-40f5-92af-5235f61f136b	da912ce5-9b66-4c10-ab6e-0ab61c377a06	Verify no pending/failed payments require action		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-01-01 00:00:00+02
1cdbf8d5-7778-46e2-8021-140e6b05f2aa	da912ce5-9b66-4c10-ab6e-0ab61c377a06	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-01-01 00:00:00+02
d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	da912ce5-9b66-4c10-ab6e-0ab61c377a06	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-01-01 03:00:00+02	\N	\N	1	0	2026-01-01 00:00:00+02
5b95006a-4ee9-42f2-8433-9f2a906fc076	da912ce5-9b66-4c10-ab6e-0ab61c377a06	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	IN_PROGRESS	\N	\N	\N	\N	1	1	2026-01-01 00:00:00+02
d8530116-b30c-46b6-95f5-f4ec22576399	e1b0712f-5046-4ecd-a3b8-936911166b46	Confirm integration uptime status using balance enquiry on MB & USSD.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-26 11:51:31.005471+02
5f6405e0-5838-4472-8980-e7df4aa665ea	060f5e39-463a-46a6-9531-e796a003fba2	Attend/follow-up and resolve iSupport requests.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 11:51:31.005471+02
a828d8e6-5aa0-43f6-b052-185219bb6a7e	060f5e39-463a-46a6-9531-e796a003fba2	Attend/follow-up and resolve SNOW issues.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 11:51:31.005471+02
819323ec-61ef-40b4-8ea5-e2657c4d4dde	744c8b30-3f4b-41bf-b68e-d31d8dfd5103	Confirm Flexidocs (V1 & V2) systems availability.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 11:51:31.005471+02
c3b04af9-374b-4919-a7c3-b6d3ccc06e12	744c8b30-3f4b-41bf-b68e-d31d8dfd5103	Ensure Self-service-account opening is up.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 11:51:31.005471+02
437ee321-8748-447c-b81e-58eb80590ec5	744c8b30-3f4b-41bf-b68e-d31d8dfd5103	Ensure robots are running.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 11:51:31.005471+02
d68c94e2-6f03-4691-9d1a-b564348a7a17	744c8b30-3f4b-41bf-b68e-d31d8dfd5103	Ensure notification service is running. (1.106)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-26 11:51:31.005471+02
c6fb135f-97b8-41ba-b799-9a7268b43543	744c8b30-3f4b-41bf-b68e-d31d8dfd5103	Ensure customer DigiLoans and StaffLoans are up and running		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-26 11:51:31.005471+02
55bcd873-e23b-4b59-a911-a00c541d917e	27907792-4164-43c4-aa7c-6446d509743a	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-01-02 00:00:00+02
455d2186-b9ab-4836-bb79-628f1fda6c47	27907792-4164-43c4-aa7c-6446d509743a	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-01-02 00:00:00+02
4137fc29-e8ef-4dd7-a49c-83c9436604b2	27907792-4164-43c4-aa7c-6446d509743a	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-01-02 00:00:00+02
4daf5629-cddc-4d3c-a44e-a2388f128aa6	27907792-4164-43c4-aa7c-6446d509743a	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-01-02 00:00:00+02
4ea1fe84-60b0-440c-bb13-046ffe1ae9d4	27907792-4164-43c4-aa7c-6446d509743a	Verify no pending/failed payments require action		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-01-02 00:00:00+02
aed63d02-8f36-429b-97e8-ec6d07501de7	27907792-4164-43c4-aa7c-6446d509743a	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-01-02 00:00:00+02
cb5f524a-6210-492b-9555-b9aaab05cc87	37b416ba-106b-493b-8153-57de70bde11b	Attend/follow-up and resolve SNOW issues.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:15:51.773546+02	\N	\N	1	1	2026-02-25 15:02:39.961586+02
c6e1713e-f34d-4a63-8be1-7a19549e33b5	e169f33a-1198-44d8-b49d-7bab4e74d3f4	Confirm Flexidocs (V1 & V2) systems availability.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:16:30.906074+02	\N	\N	1	0	2026-02-25 15:02:39.961586+02
1044852e-d3da-49b6-b1d2-df5a044c7631	e169f33a-1198-44d8-b49d-7bab4e74d3f4	Ensure Self-service-account opening is up.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:17:33.886746+02	\N	\N	1	1	2026-02-25 15:02:39.961586+02
08f8b70f-8f35-4ad3-809b-e548aa56ae80	e169f33a-1198-44d8-b49d-7bab4e74d3f4	Ensure robots are running.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:17:46.870585+02	\N	\N	1	2	2026-02-25 15:02:39.961586+02
cbc305ef-7534-4f4a-99fd-f28cb19749fc	e169f33a-1198-44d8-b49d-7bab4e74d3f4	Ensure notification service is running. (1.106)		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:17:59.588704+02	\N	\N	1	3	2026-02-25 15:02:39.961586+02
70a0cc9d-6f46-4468-8815-cc8168a3fb07	e169f33a-1198-44d8-b49d-7bab4e74d3f4	Ensure customer DigiLoans and StaffLoans are up and running		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:18:26.712357+02	\N	\N	1	4	2026-02-25 15:02:39.961586+02
2429a9a1-4133-4af4-8f93-44ea6580166a	0082e69c-e916-4404-9db2-aea855d0c934	Check all IDC services to ensure they are functioning as expected (e.g., OF Services).		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 11:51:31.005471+02
6efe24b1-b37f-4364-876d-daca19a70e9a	0082e69c-e916-4404-9db2-aea855d0c934	Confirm system availability for branches		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 11:51:31.005471+02
4c46adef-1bbf-4053-b4ce-c633fda64cd0	0082e69c-e916-4404-9db2-aea855d0c934	Check application storage: Hourly updates from disk monitor.		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 11:51:31.005471+02
544396e6-7a91-46f7-8807-293ed07db67a	0082e69c-e916-4404-9db2-aea855d0c934	Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-26 11:51:31.005471+02
ed5f2056-9435-40c0-bad0-827f172dc727	0082e69c-e916-4404-9db2-aea855d0c934	Confirm UAT environment status		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-26 11:51:31.005471+02
ca65a439-e4ef-4fd5-b971-b6c2a6660ce9	61454a83-67fa-4113-9de5-f0e26d8df90a	Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 11:51:31.005471+02
026dfd15-c38d-4ff6-9599-c14fe60285c6	61454a83-67fa-4113-9de5-f0e26d8df90a	Check and ensure RTGS folders are mounted on 0.249 (dh -h).		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 11:51:31.005471+02
019c9bb9-752b-4aaf-8884-daa0ecf7dc54	61454a83-67fa-4113-9de5-f0e26d8df90a	Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 11:51:31.005471+02
7ed36141-d918-4509-9074-81ad977d4628	61454a83-67fa-4113-9de5-f0e26d8df90a	Attend to pending/failed/missing RTGS files.		CONDITIONAL	t	PENDING	\N	\N	\N	\N	1	3	2026-02-26 11:51:31.005471+02
7b6753a5-790f-4ede-a8b6-1e0cba97374f	621a7a98-a009-4f12-a7d6-2008b8e968ff	Check all IDC services to ensure they are functioning as expected (e.g., OF Services).		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:04:33.519584+02	\N	\N	1	0	2026-02-25 15:02:39.961586+02
22a3f1f3-0bf3-4720-8de1-d10402d71b99	621a7a98-a009-4f12-a7d6-2008b8e968ff	Confirm system availability for branches		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:05:00.351532+02	\N	\N	1	1	2026-02-25 15:02:39.961586+02
8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	621a7a98-a009-4f12-a7d6-2008b8e968ff	Check application storage: Hourly updates from disk monitor.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:05:17.922537+02	\N	\N	1	2	2026-02-25 15:02:39.961586+02
f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	621a7a98-a009-4f12-a7d6-2008b8e968ff	Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:05:35.776006+02	\N	\N	1	3	2026-02-25 15:02:39.961586+02
73fd3cda-3e6a-4110-95a1-ebe959362d48	621a7a98-a009-4f12-a7d6-2008b8e968ff	Confirm UAT environment status		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:05:52.907119+02	\N	\N	1	4	2026-02-25 15:02:39.961586+02
1b97f8be-b0a8-4721-bdbf-5841c39481bc	52fb272f-0005-4b90-9184-b082e0cbe0ff	Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:06:34.957691+02	\N	\N	1	0	2026-02-25 15:02:39.961586+02
754626d5-3e9f-473d-9941-f0af57c0e600	52fb272f-0005-4b90-9184-b082e0cbe0ff	Check and ensure RTGS folders are mounted on 0.249 (dh -h).		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:07:35.803751+02	\N	\N	1	1	2026-02-25 15:02:39.961586+02
62cdb183-fb29-46de-929e-c1b359692f84	52fb272f-0005-4b90-9184-b082e0cbe0ff	Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:07:53.253813+02	\N	\N	1	2	2026-02-25 15:02:39.961586+02
89110614-8636-4ef3-8fb8-374b7b0e67c7	52fb272f-0005-4b90-9184-b082e0cbe0ff	Attend to pending/failed/missing RTGS files.		CONDITIONAL	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:09:11.259432+02	\N	\N	1	3	2026-02-25 15:02:39.961586+02
a8ade57b-b2a9-45eb-9828-35777cd2050a	52fb272f-0005-4b90-9184-b082e0cbe0ff	Check if the RTGS acceleration is Disabled.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:09:31.271802+02	\N	\N	1	4	2026-02-25 15:02:39.961586+02
33ba885a-3175-4bb3-8a10-0dd183f4191a	52fb272f-0005-4b90-9184-b082e0cbe0ff	Ensure Outgoing RTGS payments are accumulating in output folders.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:09:51.874185+02	\N	\N	1	5	2026-02-25 15:02:39.961586+02
9411dae5-51b8-4271-bf35-1b0dd8c9727b	52fb272f-0005-4b90-9184-b082e0cbe0ff	Ensure Incoming RTGS payments are not populating in incoming folders.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:10:08.574937+02	\N	\N	1	6	2026-02-25 15:02:39.961586+02
df9d43cd-56b2-47c8-b8a2-961949364be0	083bd68b-521f-4a52-88d4-b5dcb40ed003	Check the Grafana monitor for AFC intellect uptime status		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:12:33.032817+02	\N	\N	1	0	2026-02-25 15:02:39.961586+02
f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	083bd68b-521f-4a52-88d4-b5dcb40ed003	Report any exceptions on AFC Intellect Node (SAF Queue)		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:12:44.99248+02	\N	\N	1	1	2026-02-25 15:02:39.961586+02
ad6c7784-afd1-41c8-a638-178411bba7b7	083bd68b-521f-4a52-88d4-b5dcb40ed003	Attend to ATM uptime status and post screenshots in ATM Groups.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:13:11.629632+02	\N	\N	1	2	2026-02-25 15:02:39.961586+02
d7662e18-f88e-41c1-95d5-03c89ce6a944	083bd68b-521f-4a52-88d4-b5dcb40ed003	Check if Postilion portal is available.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:13:25.386614+02	\N	\N	1	3	2026-02-25 15:02:39.961586+02
8b86190c-39a7-4f0c-aa24-fdfeacced4c2	083bd68b-521f-4a52-88d4-b5dcb40ed003	Pay attention to notifications from ARMAS.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:13:40.348569+02	\N	\N	1	4	2026-02-25 15:02:39.961586+02
fa487243-31ae-4432-ac13-5a0b31a41cb5	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:14:09.51501+02	\N	\N	1	0	2026-02-25 15:02:39.961586+02
1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	Confirm Billers are up and running. (0.62)		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:14:22.681961+02	\N	\N	1	1	2026-02-25 15:02:39.961586+02
133bf704-6f26-4510-8e9c-887300748937	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	Check and ensure Wallet Services and Digi-Loans Services are functioning.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:14:36.62164+02	\N	\N	1	2	2026-02-25 15:02:39.961586+02
59106da3-58d2-4ff2-babe-1dce0f815ec3	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	Monitor Internet Banking & DigiPay.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:14:49.910806+02	\N	\N	1	3	2026-02-25 15:02:39.961586+02
fc9f65b7-1c0d-490a-af59-273fe1f06742	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	Confirm integration uptime status using balance enquiry on MB & USSD.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:15:02.749619+02	\N	\N	1	4	2026-02-25 15:02:39.961586+02
dd870f20-d032-41d6-9f36-030123168758	37b416ba-106b-493b-8153-57de70bde11b	Attend/follow-up and resolve iSupport requests.		ROUTINE	t	COMPLETED	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:15:39.030511+02	\N	\N	1	0	2026-02-25 15:02:39.961586+02
a80eb62d-af23-4516-b064-e92a72e89949	291c7bd5-054e-4f1b-9ebd-081e386d9f17	Pay attention ARMAS emails for timeouts notifications		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 17:51:22.223331+02
8969e7c1-81e9-4e84-a06b-5289f3898a68	291c7bd5-054e-4f1b-9ebd-081e386d9f17	Check Uptime status on Grafana (SAF QUEUE)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 17:51:22.223331+02
eb2aef9c-a83b-4a04-931c-82720f62d75e	291c7bd5-054e-4f1b-9ebd-081e386d9f17	Send Communication in relevant Groups if there are exceptions		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 17:51:22.223331+02
7e6aba3a-a6a8-46b5-ac1a-c2f191254d50	2a4cc8f3-1aca-4fea-8e34-8efc48996f47	Check Mobile Banking Services Uptime status by Performing Balance Enquiry		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 17:51:22.223331+02
6c26e929-236b-4fa2-bc26-4417e6daef62	2a4cc8f3-1aca-4fea-8e34-8efc48996f47	Communicate in Relevant Groups if there are any Issues		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 17:51:22.223331+02
7c4db2f6-e479-48ca-87db-2b2783b7a02a	2a4cc8f3-1aca-4fea-8e34-8efc48996f47	Check if Internet Banking Platforms are Up (DEB both Corporate and Retail)		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 17:51:22.223331+02
5302e5f4-3b68-471c-bb74-d066158fe7a6	872d0c4d-747f-4b0a-bf87-ac63240b1e12	Run EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 17:51:22.223331+02
4a211299-9a21-4efd-adfa-640b5061740f	872d0c4d-747f-4b0a-bf87-ac63240b1e12	Run StartOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 17:51:22.223331+02
ac2aaf22-04ec-4f56-b74b-26d8e28bebe2	2ede728f-8a46-4247-a52e-afc37f09eb03	Run IDC Pre-EOD-Backup		ROUTINE	t	PENDING	\N	\N	\N	\N	1	0	2026-02-26 17:51:22.223331+02
f0222e18-dd31-44a0-94b7-4a16e74cd27d	2ede728f-8a46-4247-a52e-afc37f09eb03	Run TREASURY EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	1	2026-02-26 17:51:22.223331+02
81ce69b6-81e3-4013-89c6-1ef4f0c155ad	2ede728f-8a46-4247-a52e-afc37f09eb03	Run IDC EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	2	2026-02-26 17:51:22.223331+02
b3b8c8bf-c381-4ed4-afbd-35c0a0982808	2ede728f-8a46-4247-a52e-afc37f09eb03	Run COLLECT EndOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	3	2026-02-26 17:51:22.223331+02
258d05e0-e152-4d43-b6e5-070fe960a57b	2ede728f-8a46-4247-a52e-afc37f09eb03	Run IDC StartOfDay		ROUTINE	t	PENDING	\N	\N	\N	\N	1	4	2026-02-26 17:51:22.223331+02
0fca6b94-e2a8-43fe-97e3-f9eca6b95f0a	2ede728f-8a46-4247-a52e-afc37f09eb03	Run IDC Post-EOD Backup		ROUTINE	t	PENDING	\N	\N	\N	\N	1	5	2026-02-26 17:51:22.223331+02
\.


--
-- Data for Name: checklist_instances; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_instances (id, template_id, checklist_date, shift, shift_start, shift_end, status, created_by, closed_by, closed_at, created_at, metadata, completion_time_seconds, exception_count, section_id) FROM stdin;
2fe240c2-e966-4f7f-acf9-d5f9192e0880	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-06	MORNING	2026-02-06 08:00:00+02	2026-02-06 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-06 14:27:10.678816+02	\N	\N	0	\N
487da13a-da3c-4b1d-adc2-b40f6839e394	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-07	MORNING	2026-02-07 08:00:00+02	2026-02-07 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-07 08:22:44.4975+02	\N	\N	0	\N
d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-09	MORNING	2026-02-09 08:00:00+02	2026-02-09 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-09 10:01:11.40089+02	\N	\N	0	\N
6ae1d606-2a12-44c5-8359-93c52e027356	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-10	MORNING	2026-02-10 08:00:00+02	2026-02-10 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-10 11:52:55.812093+02	\N	\N	0	\N
c8fc3940-327a-4bd3-b1d3-81037eb061fc	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-11	MORNING	2026-02-11 08:00:00+02	2026-02-11 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-11 07:21:46.646977+02	\N	\N	0	\N
621e6294-8436-4496-8fdb-4c18c29b227a	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-13	MORNING	2026-02-13 08:00:00+02	2026-02-13 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-13 15:26:51.882933+02	\N	\N	0	\N
03a079fd-78c9-4199-b3f4-f906cf9e83b6	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-14	MORNING	2026-02-14 08:00:00+02	2026-02-14 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-14 02:58:29.289841+02	\N	\N	0	\N
120cce13-900a-4a3c-a901-dbb5283e38a2	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-14	MORNING	2026-02-14 08:00:00+02	2026-02-14 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-14 18:17:47.132703+02	\N	\N	0	\N
ae288aec-a727-40cd-9a27-e80c1f73cfd4	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-15	MORNING	2026-02-15 08:00:00+02	2026-02-15 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-15 03:30:13.753037+02	\N	\N	0	\N
6333123f-5e6a-4d40-aef7-58cd30f9d1e1	21cf99ee-bdfd-43a9-bbdc-dde669aab884	2026-02-15	AFTERNOON	2026-02-15 16:00:00+02	2026-02-16 00:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-15 19:26:46.316365+02	\N	\N	0	\N
8995ad68-36a2-428b-b89f-0828773a99a5	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-16	MORNING	2026-02-16 08:00:00+02	2026-02-16 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-16 13:55:55.444598+02	\N	\N	0	\N
fb7083a9-5d69-42c8-9b64-6c7f45f3a293	21cf99ee-bdfd-43a9-bbdc-dde669aab884	2026-02-16	AFTERNOON	2026-02-16 16:00:00+02	2026-02-17 00:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-16 13:56:38.239597+02	\N	\N	0	\N
1322c5e9-0fd5-4c42-82ed-700a7aeeca36	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-17	MORNING	2026-02-17 08:00:00+02	2026-02-17 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-17 13:20:27.246741+02	\N	\N	0	\N
f6a9725f-5f42-4dce-84df-923eeaa73405	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-18	MORNING	2026-02-18 08:00:00+02	2026-02-18 16:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 13:02:16.810325+02	2026-02-18 14:30:36.680595+02	\N	\N	0	\N
cab84a21-620f-4af3-af48-e0ca03aff17a	21cf99ee-bdfd-43a9-bbdc-dde669aab884	2026-02-17	AFTERNOON	2026-02-17 16:00:00+02	2026-02-18 00:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 22:20:21.996669+02	2026-02-17 14:26:49.380254+02	\N	\N	0	\N
129654b2-e0f1-404d-8193-0e9857637d3d	21cf99ee-bdfd-43a9-bbdc-dde669aab884	2026-02-18	AFTERNOON	2026-02-18 16:00:00+02	2026-02-19 00:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 22:34:18.499316+02	2026-02-18 14:37:36.298544+02	\N	\N	0	\N
770de27a-d38f-4658-8e30-a9d28193fa71	949b7329-a40b-4281-bed9-7fe5e3ca89b9	2026-02-19	MORNING	2026-02-19 08:00:00+02	2026-02-19 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-19 22:38:44.008295+02	\N	\N	0	\N
224606de-99ae-4fb6-8e48-f0368fe7208c	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-19	MORNING	2026-02-19 08:00:00+02	2026-02-19 16:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 23:24:21.872931+02	2026-02-19 09:19:43.110551+02	\N	\N	0	\N
c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105	e67e5a68-e838-4729-b667-b39f0f9bd208	2026-02-19	AFTERNOON	2026-02-19 16:00:00+02	2026-02-20 00:00:00+02	COMPLETED_WITH_EXCEPTIONS	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 16:20:31.636201+02	2026-02-19 16:14:32.550832+02	\N	\N	0	\N
76b62f94-7025-4116-b42c-52704cefff0e	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-20	MORNING	2026-02-20 08:00:00+02	2026-02-20 16:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 14:58:17.513266+02	2026-02-20 12:26:45.34925+02	\N	\N	0	\N
cdab3d3c-afc5-4fca-8dc2-27da43af59b0	e67e5a68-e838-4729-b667-b39f0f9bd208	2026-02-20	AFTERNOON	2026-02-20 16:00:00+02	2026-02-21 00:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:49:57.205935+02	2026-02-20 14:59:18.522316+02	\N	\N	0	\N
fa5f2978-b941-41c5-8380-5d57ee92be3a	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-21	MORNING	2026-02-21 08:00:00+02	2026-02-21 16:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:37:49.835938+02	2026-02-21 13:28:12.138313+02	\N	\N	0	\N
68e7c6ff-2453-490c-b86d-b1979aefbf9d	e67e5a68-e838-4729-b667-b39f0f9bd208	2026-02-21	AFTERNOON	2026-02-21 16:00:00+02	2026-02-22 00:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 16:16:42.4781+02	2026-02-21 16:04:16.205985+02	\N	\N	0	\N
76ef73e5-4f62-423d-92df-9c8dde6e26ac	886e8091-6bc1-4505-b395-5e295d5a26a8	2026-02-22	NIGHT	2026-02-22 23:00:00+02	2026-02-23 07:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-23 01:29:19.334097+02	\N	\N	0	\N
22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	e67e5a68-e838-4729-b667-b39f0f9bd208	2026-02-22	AFTERNOON	2026-02-22 16:00:00+02	2026-02-23 00:00:00+02	COMPLETED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 01:51:25.335374+02	2026-02-22 17:50:31.288264+02	\N	\N	0	7bd4144d-68d8-4ac3-897d-245941612daf
84ffae9f-67cb-4c55-ac1e-5bdd8815323e	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-02-23	MORNING	2026-02-23 08:00:00+02	2026-02-23 16:00:00+02	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 15:07:50.00397+02	2026-02-23 10:52:03.157478+02	\N	\N	0	7bd4144d-68d8-4ac3-897d-245941612daf
3e04dadb-5423-4cd8-a0f8-c489bc35b4bd	e67e5a68-e838-4729-b667-b39f0f9bd208	2026-02-23	AFTERNOON	2026-02-23 15:00:00+02	2026-02-23 23:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-23 22:06:02.006518+02	\N	\N	0	\N
5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-01-01	MORNING	2026-01-01 07:00:00+02	2026-01-01 15:00:00+02	OPEN	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	\N	2026-01-01 00:00:00+02	\N	\N	0	7bd4144d-68d8-4ac3-897d-245941612daf
7162d594-3a2f-4985-9019-dcad712ba7a3	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	2026-01-02	MORNING	2026-01-02 07:00:00+02	2026-01-02 15:00:00+02	OPEN	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	\N	2026-01-02 00:00:00+02	\N	\N	0	7bd4144d-68d8-4ac3-897d-245941612daf
9830d7e6-b0c8-4b0d-9623-c4f9523f581b	f2fb65b6-b517-4606-b05e-48968132e99f	2026-02-25	MORNING	2026-02-25 08:00:00+02	2026-02-25 16:00:00+02	COMPLETED	42578c5c-8c58-4fdb-a090-90f581fa6b7c	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-25 15:21:26.977131+02	2026-02-25 15:02:39.995224+02	\N	\N	0	\N
f5aa320e-2452-4e65-bcee-ae7f432a1851	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	2026-02-25	AFTERNOON	2026-02-25 16:00:00+02	2026-02-26 00:00:00+02	OPEN	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	\N	2026-02-25 15:28:26.364696+02	\N	\N	0	\N
f7231a9c-56ab-4376-914b-95c29d8ae45e	f2fb65b6-b517-4606-b05e-48968132e99f	2026-02-26	MORNING	2026-02-26 08:00:00+02	2026-02-26 16:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-26 11:51:31.023455+02	\N	\N	0	\N
da729dd5-505e-4e9b-96bb-20f4ed68e715	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	2026-02-26	AFTERNOON	2026-02-26 16:00:00+02	2026-02-27 00:00:00+02	OPEN	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	\N	2026-02-26 17:51:22.251983+02	\N	\N	0	\N
\.


--
-- Data for Name: checklist_item_activity; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_item_activity (id, instance_item_id, user_id, action, comment, created_at) FROM stdin;
db9eb1f5-dedf-4702-8ad6-f4aa9b971cf6	69852d9c-19e2-4ea5-8e56-c66af529ba99	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:06:01.291793+02
a2321cb3-d65b-4d11-8c66-fe607202d291	69852d9c-19e2-4ea5-8e56-c66af529ba99	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:06:03.44394+02
1b93ad4e-71bf-4822-8c07-591da0685247	69852d9c-19e2-4ea5-8e56-c66af529ba99	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:06:06.487302+02
4c1a8c43-1f26-440e-bf4f-5bb1ad82b4ab	69852d9c-19e2-4ea5-8e56-c66af529ba99	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:06:11.566632+02
249a3930-68ba-44f0-895a-5d3c1ceff869	0a366f3b-f74e-4df2-84f8-50a7d06b7050	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:10:45.666027+02
4eb7a706-47f1-4951-92a8-0befd7be6f6c	a782ec4d-9138-41d0-bd8c-54076a47bdc5	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:12:24.590783+02
09e52fb2-d36f-4e6d-b81d-e5f17ce80ed4	f6b05d1a-2a39-4a2b-8c41-4b939f52e79a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:22:57.58616+02
0b2a34c8-89da-49cc-b754-998f6cc8ce8c	346a59e9-60af-4a0f-9fcd-10e5cd3ef269	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:33:21.934716+02
e11cd6ca-064f-4098-b8c6-5264cfcb4a02	c2fc8bd1-9ed5-4972-a9b4-5c7d432f8f52	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 15:34:04.747299+02
09061cbb-4a4a-4311-a302-826827833d2d	2461598e-b183-4772-8338-e0fda14d1f5b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-06 19:31:37.24716+02
b4694b2b-cf20-4835-94f1-65d64ebeb043	c33dad2c-c04c-410d-a340-64a7e636fe71	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-07 23:55:31.229607+02
7fbd32bb-1a90-472c-9804-c534c0e56692	7c225065-bc1e-4c20-9890-cae6c46813b6	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-09 11:10:51.42946+02
7cebaeb1-9030-43e1-8c4f-2a8b304915e7	7c225065-bc1e-4c20-9890-cae6c46813b6	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-09 11:11:22.908431+02
0eabc721-e770-435b-a27d-c08d686cc351	01e20784-f15e-4cc0-934e-0de2ece874b3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-09 11:11:55.319663+02
6a390f89-1f3e-4b6c-88ea-297b93249bbf	966c8310-0eab-4727-b6ff-daf48aeae197	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-10 13:12:36.673945+02
5d8da8a9-374c-4ed5-a082-fc70325ac27f	966c8310-0eab-4727-b6ff-daf48aeae197	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-10 13:13:05.572486+02
dd446d9f-7a6c-430b-936f-44bbcccf38cb	c1bf3258-1ea1-408d-93cb-cc7f6bd126aa	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-10 13:13:27.016712+02
c1800fc2-6872-41b6-bdbf-73d751fa6023	1827f9fd-276a-485d-a3f8-42763e6ad566	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-13 15:27:54.171178+02
83da1cfd-57b7-4ee1-9c06-3e21a73a4a83	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-14 18:18:06.046474+02
fdb5b94c-18a1-48e5-a2b5-8057e1b9993f	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-15 03:37:47.707835+02
0022e617-8688-49c6-abf5-c6bf8f75c6cc	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-15 19:12:59.958291+02
55cde415-4761-4b12-b37d-b762a0a00d3b	139946c5-bfa1-41aa-b386-0e7fc7f06ba4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-15 19:13:25.827876+02
d3dc4ccb-b830-4540-ab8e-b9ed63357d28	139946c5-bfa1-41aa-b386-0e7fc7f06ba4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-15 19:13:43.577293+02
df3637ad-fb7b-44d7-baa6-5ef7259aaec9	16dd4e74-1cca-4c14-b596-a05d8f0f74f0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-15 19:27:03.339504+02
818db86c-cd53-490c-b3ac-376357ca3677	d7771ee5-18d2-4e21-812e-0436e88a6f2f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-16 13:56:55.774678+02
6efeb76c-841b-455d-94da-5d84f85f60b0	ef9074a2-8ebf-451f-b462-d59445a21a63	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-16 20:28:05.024535+02
cff5c801-124a-420c-8770-b76535312a68	00105457-f839-4b27-810b-3cbdd48d350f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-17 08:41:30.732958+02
650616f4-5f96-4910-9531-568a9098c176	00105457-f839-4b27-810b-3cbdd48d350f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-17 08:42:01.504197+02
61add542-e867-4a7d-b9d1-2a293211d578	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-17 14:31:18.124438+02
1edb4919-54c3-46ec-967d-9e06adae785d	9944b4c0-0896-4340-9cbe-88bc1bbdc47f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-18 09:17:33.093274+02
a23d6323-fa4f-4920-9e4f-af5ea5fadb39	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-18 14:01:49.022488+02
1b6dab97-ed97-4a56-80ec-0831fe459dce	02126b33-3a76-43f9-96b7-59c05f5e66fa	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-18 14:31:24.489109+02
32ed3b7b-eb13-4349-9e7c-808349b42e15	02126b33-3a76-43f9-96b7-59c05f5e66fa	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-18 14:34:26.477457+02
17f1fa07-3bf3-4a6b-beca-24d1ccd1ba6f	62134017-f13a-46b7-8025-ac81779b3ecf	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-18 14:35:10.446216+02
96fd6b11-86b9-4b9b-81be-096d37d9decf	62134017-f13a-46b7-8025-ac81779b3ecf	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-18 14:35:21.996453+02
00019254-b428-437a-9948-2e4e8f799203	048346ea-8ed0-4ceb-bfd9-da95cde11254	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-18 14:46:36.557649+02
272058d1-f8db-40dd-b081-4ef2c2157a7b	68fe6425-63a4-45d6-9769-f6c89a65ab3b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 09:20:00.883855+02
470f1031-c279-4ba5-8807-af58d9a40fa8	420e3103-d3f9-4b6f-a07c-a834296e0693	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 11:33:48.10096+02
20ab4439-3c15-4ffb-92d2-b25a2d1be858	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-19 16:15:13.323998+02
bb0b5c79-87f3-4ae0-9f58-9f42f18a6006	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-19 16:16:26.446476+02
94184626-f464-42e2-a3ed-d9f8317ac937	d963f2b8-26e0-4684-8d98-8e1ce8703d21	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-19 16:16:35.572487+02
13dc83f5-6c25-4c45-b406-ebc6e8ab4ec0	d963f2b8-26e0-4684-8d98-8e1ce8703d21	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-19 16:17:57.872468+02
34619836-8a95-4670-b360-e3bb443ee796	633e27c8-5ca7-4234-95b8-7bcc2113b37f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-19 16:18:07.965281+02
ddc6ffee-0f2a-4c0c-b37c-6c03fa4dc233	633e27c8-5ca7-4234-95b8-7bcc2113b37f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-19 16:18:17.882079+02
0727f48c-9c6d-4fac-925f-9393b89af36f	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 21:22:13.928093+02
dd67e941-03c9-4c18-bd2a-73b698ee12f9	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 21:50:42.418627+02
aae9fad9-3a50-42a3-8f2a-9614b09e8ae9	048346ea-8ed0-4ceb-bfd9-da95cde11254	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 22:34:07.897254+02
41b6dab4-924a-4b38-aa87-224a94f4ac5d	4060ea67-d475-4102-95cc-b44e26e90221	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 22:45:21.215134+02
d7e0a8e8-eb0e-4b6a-bbec-b3ae160785c0	4060ea67-d475-4102-95cc-b44e26e90221	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 22:45:46.633619+02
f983d55a-7c60-4400-8434-8aebe623a48a	68fe6425-63a4-45d6-9769-f6c89a65ab3b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 23:23:23.120608+02
3832c410-e91d-4e65-a3cb-2618143d8cc0	420e3103-d3f9-4b6f-a07c-a834296e0693	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 23:23:54.360974+02
835756fc-377a-4062-b1cc-5fbbf434e96d	a47e0016-976c-461c-9dac-67ba2d08ac24	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 23:50:16.632835+02
4d81b014-e768-419f-b44d-9b39ae23a0a3	a47e0016-976c-461c-9dac-67ba2d08ac24	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 23:50:25.682213+02
5e5d4239-64f8-4e84-905e-b07c01fd865b	bf9c0f1f-d438-4391-b650-f3755f0a1941	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 23:50:33.8005+02
d93ed348-f1f0-4cd6-8d8e-207bb52a4c8e	bf9c0f1f-d438-4391-b650-f3755f0a1941	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-19 23:50:42.608703+02
e940c4bd-9a05-4465-9c77-4e81bf4f9f94	d2515dfd-e9d8-49f9-8d84-e9e3cb5d0cc8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-19 23:50:52.17259+02
0060bb61-1098-496f-bdc3-b87b230237c8	a37fbaa0-4347-417e-8873-957686e23ce3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-20 12:26:54.709123+02
a2870c41-7244-4bdc-99f4-0e8bed4cf46a	a37fbaa0-4347-417e-8873-957686e23ce3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-20 14:57:40.198692+02
2f2cd0c4-6834-4a45-9d43-1dfc8b788152	eec31f4a-7f57-4131-8026-05c1b2c8e368	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-20 14:57:50.724394+02
b297b436-a75c-4a5f-a714-8c954beb026b	eec31f4a-7f57-4131-8026-05c1b2c8e368	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-20 14:58:01.71847+02
98e82e96-aa02-4483-8ce2-a23b0ee0df5a	0ce8602c-a6f8-4805-aec8-27a715bd5153	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-20 14:59:31.638086+02
0757ebd8-ef8d-4681-9bed-7f39018d74f5	359797d8-91b1-49da-aca3-37739ae99cad	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-20 15:00:48.757852+02
98b14eb7-08d2-4271-8bff-52c8a208ba2b	06ea8fe9-53ce-4cef-baf4-1831dab46f39	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-20 18:25:44.166489+02
ff872fa5-d7e6-4df7-bb3b-4dae2914d417	06ea8fe9-53ce-4cef-baf4-1831dab46f39	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-20 18:26:42.596342+02
10c505d7-fbf6-429d-8924-ebc390cdf4a0	0ce8602c-a6f8-4805-aec8-27a715bd5153	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-20 18:27:01.827437+02
9ddda996-d0c5-4658-a5bf-5f696221fc1d	359797d8-91b1-49da-aca3-37739ae99cad	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-20 18:27:49.212798+02
239d3388-2bb0-46b4-a32c-748d233ecb2b	ece87da3-06a9-4b2b-a087-c4e3a362aa85	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-21 13:28:41.506431+02
67fd7120-1abc-4926-8e10-33e1e3c5af3b	225835b3-c25b-408c-bb1c-87acbe76c668	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-21 13:35:13.325644+02
3d155b9f-5de9-49fe-b0b8-cb3c6d806db3	225835b3-c25b-408c-bb1c-87acbe76c668	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-21 13:35:22.083899+02
493658cc-9824-4692-87e3-47f9bddc18cb	ece87da3-06a9-4b2b-a087-c4e3a362aa85	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-21 13:35:32.995663+02
21e68a84-ac53-4f18-b2ef-d60d98ce0833	83c587a9-11c7-4784-acd1-b8581c95588e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-21 16:21:37.444532+02
012f5ce3-dbaf-4180-a5ad-06f6b7866f97	fb3f2525-6df4-41c8-b02c-7bef194e7867	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-22 16:14:05.611535+02
bb528f39-187c-45bc-8e82-8a6649d56d3a	02625e8d-9e0d-4873-9add-f8b9af9624e8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-22 16:16:02.875796+02
a0e04288-e61a-4a5b-a469-ead18b285104	02625e8d-9e0d-4873-9add-f8b9af9624e8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-22 16:16:14.083778+02
7d3420c2-68d7-44e9-a672-bbb3ee53e9da	fb3f2525-6df4-41c8-b02c-7bef194e7867	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-22 16:16:22.067667+02
188aa710-3988-4019-b7a5-e63d88206cf5	83c587a9-11c7-4784-acd1-b8581c95588e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-22 16:16:31.453682+02
3670181d-d7bc-407a-b3a2-221726016c69	f632ef1b-67df-414d-9c72-1e7318c898ed	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-22 18:04:49.894514+02
ab99f833-d830-451f-b257-ee6d45bbd577	a934b582-4731-4714-861d-8458f5c87f64	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-22 18:05:33.167919+02
0596c2ef-d24e-4271-acc9-65f507b5a78f	f632ef1b-67df-414d-9c72-1e7318c898ed	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-22 19:49:13.138096+02
1d29926b-cfb6-4878-ba15-348935142b55	a934b582-4731-4714-861d-8458f5c87f64	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-22 21:42:38.493678+02
d2de3b85-fa8d-47c9-998f-76d01be8fe41	c7b453f9-f4a1-4c92-88eb-db46d9bd503f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-22 21:43:04.290885+02
78f2f415-e5c8-4b2f-9402-bd9b8286226f	c7b453f9-f4a1-4c92-88eb-db46d9bd503f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-22 21:43:30.389345+02
c8e56c49-c2c6-4f1a-a76f-f2442e94120a	9b080454-6450-48ac-a06b-ced6a518bed3	42578c5c-8c58-4fdb-a090-90f581fa6b7c	STARTED	\N	2026-02-23 10:52:29.702619+02
35d104f7-ae7c-40e0-8349-2c5ba2a50de1	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-23 12:49:26.946964+02
9e8055c3-bd98-425f-bf39-a58fc672a8c6	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-23 12:49:29.242358+02
3fc40da2-6e60-438d-b345-517f4895169d	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-23 12:49:32.459+02
4b857581-6a38-4130-b53b-6c7d52f69a07	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-02-23 12:49:37.842198+02
b1e3c47b-7649-47d7-bf83-b6eaaa25bf5a	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-23 12:51:20.494443+02
1b40422b-6296-4fe2-a62d-d15be433e21e	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-23 12:51:23.200904+02
fd8ed7d8-a322-42c1-8d71-e66e3c3ac32c	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-23 12:51:27.175315+02
6e9ba999-a2d5-4d26-b858-2ab35e1d7204	98a18692-d7eb-4f41-b941-5995ed236831	785cfda9-38c7-4b8d-844a-5c8c7672a12b	COMPLETED	\N	2026-02-23 12:51:33.274977+02
2465aa3b-5f48-4ba7-84fb-cc6438ca8fdb	9b080454-6450-48ac-a06b-ced6a518bed3	42578c5c-8c58-4fdb-a090-90f581fa6b7c	COMPLETED	\N	2026-02-23 15:06:34.808011+02
fb6577f1-21d0-4a37-bfc7-b4db2dd1856f	da912ce5-9b66-4c10-ab6e-0ab61c377a06	785cfda9-38c7-4b8d-844a-5c8c7672a12b	STARTED	\N	2026-01-01 00:30:00+02
a9e5008c-537f-497a-8c4c-c3af157e67c5	3bc70eb7-1d33-47cf-9115-f114a4130d7f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:04:02.080547+02
55f51832-736d-4682-8dde-6c1d4d1f0fce	3bc70eb7-1d33-47cf-9115-f114a4130d7f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:04:10.276419+02
2d3f4518-c3dd-4079-9f5f-78bc0458ff9c	621a7a98-a009-4f12-a7d6-2008b8e968ff	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:04:16.123291+02
f1fe501b-ed88-4a51-989b-3c724bb91547	621a7a98-a009-4f12-a7d6-2008b8e968ff	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:06:09.908596+02
4116f5de-4050-452a-b800-57623468d85d	52fb272f-0005-4b90-9184-b082e0cbe0ff	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:06:20.354177+02
4a5526ed-1fe8-4220-8e83-3f03596a5611	52fb272f-0005-4b90-9184-b082e0cbe0ff	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:10:20.73175+02
0caf613f-5c66-4c34-9790-922c9e822b31	083bd68b-521f-4a52-88d4-b5dcb40ed003	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:10:27.172611+02
fdc7283f-2c86-4af4-ac1f-8026110e5925	083bd68b-521f-4a52-88d4-b5dcb40ed003	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:13:49.45378+02
d0431dc0-b862-4dfe-911e-40da3fbeb559	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:13:59.40374+02
ae47c172-6cf3-4ef4-9283-1ee8fccd8431	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:15:17.181332+02
e37d618f-7fb0-444c-b1eb-e5f6e76ead9c	37b416ba-106b-493b-8153-57de70bde11b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:15:28.073356+02
da4003d3-63f0-485b-8671-50237b8a1f87	37b416ba-106b-493b-8153-57de70bde11b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:16:11.796547+02
0cccf8ee-a871-461e-8f52-199c6734e676	e169f33a-1198-44d8-b49d-7bab4e74d3f4	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:16:17.632003+02
4fa47787-25f7-4d18-ae13-b506545bfe6b	e169f33a-1198-44d8-b49d-7bab4e74d3f4	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:18:35.406003+02
1329ef1d-5da8-44dc-97e6-e1dc93134b90	ecfaaeb4-1522-42f1-8800-63173f081f43	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	STARTED	\N	2026-02-25 15:18:45.213234+02
d202f87b-5bca-4b6e-b505-3f17dc3e69bf	ecfaaeb4-1522-42f1-8800-63173f081f43	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	COMPLETED	\N	2026-02-25 15:19:12.884708+02
\.


--
-- Data for Name: checklist_overrides; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_overrides (id, instance_id, supervisor_id, reason, created_at) FROM stdin;
\.


--
-- Data for Name: checklist_participants; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_participants (id, instance_id, user_id, joined_at, participant_section_id) FROM stdin;
4920695a-9fa1-4a2d-80d9-b219d983ec27	2fe240c2-e966-4f7f-acf9-d5f9192e0880	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-06 19:45:42.531853+02	\N
69ea77fe-82e3-488a-a629-323cb8f19a68	487da13a-da3c-4b1d-adc2-b40f6839e394	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-07 08:23:37.768137+02	\N
f4306d5c-165d-448e-b69d-d14704017a08	487da13a-da3c-4b1d-adc2-b40f6839e394	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-07 23:54:43.729775+02	\N
ab6ed704-cacc-4c21-b198-eae87bfd1fd4	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-09 10:01:11.374152+02	\N
789f55bf-e8e2-4420-96a0-9cee1cdae9b6	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-09 10:01:11.374152+02	\N
529e81fc-666c-456c-9f99-9c89cfe9c848	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-09 10:01:11.374152+02	\N
7265587b-051e-41ea-b00e-537c5134c939	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-09 10:01:11.374152+02	\N
4ad0e523-1602-4758-a935-27e9e1044989	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-09 10:01:11.374152+02	\N
c2127267-edc9-42e8-a68d-379cf19755d2	6ae1d606-2a12-44c5-8359-93c52e027356	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-10 11:52:55.78259+02	\N
96a05357-e0b7-4204-8b37-109b78469d09	6ae1d606-2a12-44c5-8359-93c52e027356	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-10 11:52:55.78259+02	\N
dfa66cd7-7c96-465a-ae6d-87cb84b18eaf	6ae1d606-2a12-44c5-8359-93c52e027356	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-10 11:52:55.78259+02	\N
b25b396c-9985-417b-abf8-86f612cb79b6	6ae1d606-2a12-44c5-8359-93c52e027356	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-10 11:52:55.78259+02	\N
8760f2d3-d4b7-4acc-9839-ae46ced0a99f	6ae1d606-2a12-44c5-8359-93c52e027356	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-10 11:52:55.78259+02	\N
ea69ea37-3277-4e32-954e-36b514806db8	c8fc3940-327a-4bd3-b1d3-81037eb061fc	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-11 07:21:46.618438+02	\N
647bd602-8a12-4b3a-9a91-a2a1f71d513c	c8fc3940-327a-4bd3-b1d3-81037eb061fc	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-11 07:21:46.618438+02	\N
3f3422d4-69b7-441d-aa6d-0df33345f136	c8fc3940-327a-4bd3-b1d3-81037eb061fc	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-11 07:21:46.618438+02	\N
a79ce93d-6668-4d20-93af-86778d29953e	c8fc3940-327a-4bd3-b1d3-81037eb061fc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-11 07:21:46.618438+02	\N
3f365015-3abe-4e11-a77f-abf44e5ebdba	c8fc3940-327a-4bd3-b1d3-81037eb061fc	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-11 07:21:46.618438+02	\N
6147d25b-730f-411f-b5cb-01cdef56616c	c8fc3940-327a-4bd3-b1d3-81037eb061fc	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-11 07:21:46.618438+02	\N
89abb311-8cb8-4ed5-ad82-5c70c257608f	621e6294-8436-4496-8fdb-4c18c29b227a	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-13 15:26:51.853993+02	\N
9614cdad-716c-48ca-8a3c-86617b629e60	621e6294-8436-4496-8fdb-4c18c29b227a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-13 15:26:51.853993+02	\N
a4e28dbc-5cf9-49f6-af40-4fef78896a4c	621e6294-8436-4496-8fdb-4c18c29b227a	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-13 15:26:51.853993+02	\N
3386d7fb-b617-4fb4-b493-d603ec67f2ff	621e6294-8436-4496-8fdb-4c18c29b227a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-13 15:26:51.853993+02	\N
361bbd37-92ec-4725-b57f-15fa733974cb	621e6294-8436-4496-8fdb-4c18c29b227a	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-13 15:26:51.853993+02	\N
2eedb8c3-33a4-4085-bc67-5a85255d547a	621e6294-8436-4496-8fdb-4c18c29b227a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-13 15:26:51.853993+02	\N
1ffe47fe-48e6-4c87-a2a1-b51b47e36b91	ae288aec-a727-40cd-9a27-e80c1f73cfd4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-15 19:13:50.791635+02	\N
f9d6c2f8-b3fd-4259-996a-dcb2687752d0	8995ad68-36a2-428b-b89f-0828773a99a5	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-16 13:55:55.420621+02	\N
333577e7-0721-4536-9e5e-5476c16e379f	8995ad68-36a2-428b-b89f-0828773a99a5	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-16 13:55:55.420621+02	\N
c80cb47f-39a9-422f-8ee2-a8c04acb2285	8995ad68-36a2-428b-b89f-0828773a99a5	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-16 13:55:55.420621+02	\N
e8247333-a722-4dfd-8257-d0767f0a0f41	8995ad68-36a2-428b-b89f-0828773a99a5	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-16 13:55:55.420621+02	\N
d56d0d95-dc03-4320-aa0d-bb1ce7a7fdd2	8995ad68-36a2-428b-b89f-0828773a99a5	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-16 13:55:55.420621+02	\N
c0e5ec2f-804b-4dfa-9768-dfc45d02afa9	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-17 13:20:27.229941+02	\N
d9594837-fd58-4bfe-847b-e3983503af52	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-17 13:20:27.229941+02	\N
b3df114b-679d-496f-b8cc-e756a988f606	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-17 13:20:27.229941+02	\N
25314fa0-f996-4f16-9567-1a97388721d4	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-17 13:20:27.229941+02	\N
d63ebff0-8164-4d5d-b052-55a8b4353cf1	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-17 13:20:27.229941+02	\N
e954dd3a-ff44-47c0-bdd6-6a8d95a09092	f6a9725f-5f42-4dce-84df-923eeaa73405	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-18 14:30:36.649411+02	\N
2c1cee5e-11d5-4cfd-8dfd-a2c9edb6ddee	f6a9725f-5f42-4dce-84df-923eeaa73405	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-18 14:30:36.649411+02	\N
72d94cbf-96ed-4fe6-9d53-123dbbe3ad9c	f6a9725f-5f42-4dce-84df-923eeaa73405	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18 14:30:36.649411+02	\N
81390544-8ebb-4aa4-8dbe-022792f81c10	f6a9725f-5f42-4dce-84df-923eeaa73405	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-18 14:30:36.649411+02	\N
41d6bb36-e13b-4837-ba86-2eae13ab77c3	f6a9725f-5f42-4dce-84df-923eeaa73405	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18 14:30:36.649411+02	\N
86a99d1f-5e7c-4655-89c9-bab7c106fbc5	224606de-99ae-4fb6-8e48-f0368fe7208c	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-19 09:19:43.087971+02	\N
d95fbc75-4dc8-4098-9595-125d356eb77d	224606de-99ae-4fb6-8e48-f0368fe7208c	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-19 09:19:43.087971+02	\N
db7d775b-488c-478b-b6d1-9ed4aff2e1ba	224606de-99ae-4fb6-8e48-f0368fe7208c	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 09:19:43.087971+02	\N
613caaee-f7a0-43ff-8c12-aa4b88460d2c	224606de-99ae-4fb6-8e48-f0368fe7208c	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-19 09:19:43.087971+02	\N
cd22a174-60ff-41e5-899f-b3e4aa71088d	224606de-99ae-4fb6-8e48-f0368fe7208c	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 09:19:43.087971+02	\N
3166b3f5-3242-4fd6-8e53-75cf708c708d	cab84a21-620f-4af3-af48-e0ca03aff17a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 22:20:03.788038+02	\N
5204cfcc-0471-47ff-9c36-b485d7f32288	770de27a-d38f-4658-8e30-a9d28193fa71	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-19 22:38:43.982585+02	\N
8484b359-9838-49a3-98ef-428552b1d0fc	770de27a-d38f-4658-8e30-a9d28193fa71	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-19 22:38:43.982585+02	\N
0c57b5d3-32d0-4a93-aaa0-095beec47f2c	770de27a-d38f-4658-8e30-a9d28193fa71	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 22:38:43.982585+02	\N
35a7e5aa-bd0d-4658-992c-b996d98e6f14	770de27a-d38f-4658-8e30-a9d28193fa71	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-19 22:38:43.982585+02	\N
f7fa3bd7-1e16-4d66-8f34-547614ddc04d	770de27a-d38f-4658-8e30-a9d28193fa71	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19 22:38:43.982585+02	\N
215f1aa7-9e38-4256-b9f7-6aa2fddd8916	76b62f94-7025-4116-b42c-52704cefff0e	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-20 12:26:45.327905+02	\N
89dfdce0-aff7-4c20-9a3a-29687709206f	76b62f94-7025-4116-b42c-52704cefff0e	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-20 12:26:45.327905+02	\N
5a04b527-744a-456f-b9ca-15dbd8cd40e5	76b62f94-7025-4116-b42c-52704cefff0e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 12:26:45.327905+02	\N
c1720eff-85b0-4b13-8004-008c5f44dc8c	76b62f94-7025-4116-b42c-52704cefff0e	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-20 12:26:45.327905+02	\N
473a2eb6-d75e-4f61-9a5f-3438ba15cf4a	76b62f94-7025-4116-b42c-52704cefff0e	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-20 12:26:45.327905+02	\N
4df7e534-12a8-4838-9046-e69835286be3	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20 18:28:09.955598+02	\N
4089dae2-3c29-4c3d-96aa-1ab98b48678b	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-20 18:29:44.35947+02	\N
eb504656-c494-4eab-a9da-4ce9d6a45530	fa5f2978-b941-41c5-8380-5d57ee92be3a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-21 13:36:08.702513+02	\N
1b1e4bc1-b032-4d0a-b485-1eb921aaa2e4	fa5f2978-b941-41c5-8380-5d57ee92be3a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 13:36:29.93785+02	\N
770b395b-5a41-404f-9d95-b97e67556e43	68e7c6ff-2453-490c-b86d-b1979aefbf9d	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-21 16:04:52.458553+02	\N
98e03c65-e7bf-4de7-8827-b2c13914fa56	68e7c6ff-2453-490c-b86d-b1979aefbf9d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-21 16:05:29.80034+02	\N
9d0800ef-d7f3-4040-ba3e-5f8b8bc76e42	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22 18:04:43.548235+02	\N
f4d630f8-1d9f-4e31-82e5-cfbef427aad9	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-22 21:46:16.62088+02	\N
e19aa8fc-77b9-4d4d-82a2-35961f140c83	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-22 22:11:05.167431+02	\N
ff14f222-a91b-4c2b-a798-b20271fdce6d	76ef73e5-4f62-423d-92df-9c8dde6e26ac	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 01:29:19.37941+02	\N
2a25fdbf-bc92-4fcd-a50d-fa176f9ecd65	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-23 10:52:03.125852+02	\N
25d8bff5-e96f-4f1a-b750-f785b3b95a78	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-23 10:52:03.125852+02	\N
46e1c5fe-fb03-4aa0-ba2f-53a3fb9424f9	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 10:52:03.125852+02	\N
4f91e1d7-3ccb-4e96-937b-696b06b842da	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-23 10:52:03.125852+02	\N
400c289f-5cd8-4df5-9cda-efc0da484a0d	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-23 10:52:03.125852+02	\N
f794d72f-f9da-46af-ab87-791ada718c3c	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-23 11:13:26.145341+02	\N
4b0a4475-94a5-4004-a414-d9fe145eb7dc	3e04dadb-5423-4cd8-a0f8-c489bc35b4bd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 22:06:02.03628+02	\N
b36213b9-683f-48a8-9840-23a81a81fc70	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-24 11:16:45.911067+02	\N
61ad5681-4039-4889-8fba-db48acf96a44	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-24 11:16:45.911067+02	\N
19597b95-405c-4292-a378-c7f831de04d4	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-24 11:16:45.911067+02	\N
56ed37a3-bdf0-464d-8d8d-eef548cb1e83	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-24 11:16:45.911067+02	\N
e63d1e9a-b5ee-4575-832b-f002b08924e6	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-24 11:16:45.911067+02	\N
c1c7bfd4-c0c0-401f-bde1-44d13bdc4402	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-24 11:17:05.146753+02	\N
6b8500b2-b1b7-44d7-a919-fc4360633b97	7162d594-3a2f-4985-9019-dcad712ba7a3	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-24 15:26:01.652797+02	\N
172e7e12-24e6-4e6d-a18b-aeead8b6f8b3	7162d594-3a2f-4985-9019-dcad712ba7a3	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-24 15:26:01.652797+02	\N
cd11a9a7-5a43-49ac-bbae-76f8375fdc21	7162d594-3a2f-4985-9019-dcad712ba7a3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-24 15:26:01.652797+02	\N
2031eef9-bda1-49fb-bcd4-2d0ac4d35b50	7162d594-3a2f-4985-9019-dcad712ba7a3	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-24 15:26:01.652797+02	\N
57efc671-dbc3-4984-9bf6-84871148f3d4	7162d594-3a2f-4985-9019-dcad712ba7a3	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-24 15:26:01.652797+02	\N
5ec621af-59f0-4899-8f5a-9972028554ec	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-25 15:02:39.961586+02	\N
c87c2abd-2431-433e-af78-7ff7e800d220	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-25 15:02:39.961586+02	\N
a4ca387d-a39e-4567-87c9-2c7d4ad1afca	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-25 15:02:39.961586+02	\N
6ee5c0e6-064b-4da1-b2e8-f9cd8d0fc753	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-25 15:02:39.961586+02	\N
1d4d0083-c5c2-40b9-ad18-091e4d8e4b61	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:02:39.961586+02	\N
a8ac32e4-fb92-4b5e-9a5c-adb2b3a22f8d	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-25 15:03:03.980531+02	\N
fc868d3d-5c9c-475b-b361-eb85a070b3be	f7231a9c-56ab-4376-914b-95c29d8ae45e	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-26 11:51:31.005471+02	\N
33d4948c-c785-4e74-8c2d-08ab55b18f9d	f7231a9c-56ab-4376-914b-95c29d8ae45e	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-26 11:51:31.005471+02	\N
64d04708-a2d7-47c1-81ed-2a16e872596a	f7231a9c-56ab-4376-914b-95c29d8ae45e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-26 11:51:31.005471+02	\N
eda3688e-3eab-4b15-9730-02305ac1b90f	f7231a9c-56ab-4376-914b-95c29d8ae45e	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-26 11:51:31.005471+02	\N
f5023121-40c3-4b60-9a18-c25017803e91	f7231a9c-56ab-4376-914b-95c29d8ae45e	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-26 11:51:31.005471+02	\N
\.


--
-- Data for Name: checklist_scheduled_events; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_scheduled_events (id, template_item_id, event_datetime, notify_before_minutes, notify_roles, notify_all, created_by, created_at) FROM stdin;
\.


--
-- Data for Name: checklist_template_items; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_template_items (id, template_id, title, description, item_type, is_required, scheduled_time, notify_before_minutes, severity, sort_order, created_at, is_active) FROM stdin;
0f249e92-0699-43cc-a19d-2b547b1659de	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 07:00	ICT & Digital. Refer to night shift handover notes if pending.	TIMED	t	07:00:00	5	5	100	2026-01-18 21:16:20.467849+02	t
98e51e44-8587-429f-afc9-d3dd6ff7cac2	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Check all IDC services are functioning (OF Services)	Confirm IDC operational status @ 07:00	ROUTINE	t	\N	0	5	200	2026-01-18 21:16:20.73237+02	t
4f9c230a-af95-4373-9b99-fb119172edf5	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Attend to handover notes from previous shift	Escalate unresolved issues and document at end of checklist	CONDITIONAL	t	\N	0	4	300	2026-01-18 21:16:20.988514+02	t
acfb841b-188b-4c3c-9d3f-c9c5d0f103f3	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Check and action system exceptions, locks, and logs	Escalate where applicable	ROUTINE	t	\N	0	5	400	2026-01-18 21:16:21.2483+02	t
831c3194-80eb-4e0e-a034-e6f21a2dc121	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Check services and server disk space (Apps & Databases)	IDC, Mobile Banking ATE, Billers, Postilion, Internet Banking, RTGS, DigiPay, SMS Alerts, ZEEPAY	ROUTINE	t	\N	0	5	500	2026-01-18 21:16:21.504389+02	t
6d016308-d725-4dbc-9cc9-65117ebe17c7	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Extract All-Accounts List (IDC & DigiPay) and upload to Trustlink STP	Upload to C:\\TRUSTLINK\\PROD\\RTGS\\AccListToSTPLink on server 0.45 by 07:40	TIMED	t	07:40:00	0	5	600	2026-01-18 21:16:21.759738+02	t
c082421d-e425-483a-af25-9d0bc34d3994	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Verify RTGS folder monitoring is enabled	Log in to the CFT site on 0.45, navigate to Flow Definitions -> Folder Monitoring section	ROUTINE	t	\N	0	4	700	2026-01-18 21:16:22.014178+02	t
d972d97c-98f3-44a4-b466-4378ba8e4c01	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Verify RTGS acceleration is disabled	on 0.45	ROUTINE	t	\N	0	4	800	2026-01-18 21:16:22.268899+02	t
235ad813-678e-4445-a672-bd1e81cb50ae	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Ensure RTGS folders mounted on IDC App Servers	Validate using df -h on servers 1.108 & 1.109	ROUTINE	t	\N	0	5	900	2026-01-18 21:16:22.524002+02	t
e28853d6-01af-4b3d-ae74-bd68757707e0	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Ensure RTGS folders mounted on Mobile Banking Server	Validate using df -h onServer 0.249	ROUTINE	t	\N	0	5	1000	2026-01-18 21:16:22.778553+02	t
5a1d9165-2f2c-4631-8172-3bbcf8872f34	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Ensure SWIFT folders mounted on IDC App Servers	Servers 1.108 & 1.109	ROUTINE	t	\N	0	5	1100	2026-01-18 21:16:23.033213+02	t
5590d039-5666-4269-b9f5-f944e12c4e08	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Confirm Incoming RTGS payments are settling	Check on server 0.45	ROUTINE	t	\N	0	5	1200	2026-01-18 21:16:23.287923+02	t
bfa0ee7c-6854-458e-93e4-be897eff9cee	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Confirm Outgoing RTGS payments are settling		ROUTINE	t	\N	0	5	1300	2026-01-18 21:16:23.542869+02	t
77ada893-48a4-4f71-9934-aa472119e528	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Escalate database issues to Database Administrators		CONDITIONAL	t	\N	0	5	1400	2026-01-18 21:16:23.798181+02	t
b20835ea-defa-4600-afb1-127bd1ea1164	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Escalate infrastructure issues to Infra Team		CONDITIONAL	t	\N	0	5	1500	2026-01-18 21:16:24.052493+02	t
c96306bb-557e-4348-bfde-079c4c94f573	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Check and attend to logged issues on iSupport		ROUTINE	t	\N	0	4	1600	2026-01-18 21:16:24.308361+02	t
fe53c635-3b91-4844-8ee9-8cb20a14ebf7	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Verify USSD & Mobile Banking functionality	Test balance enquiry *276# and AFCLink	ROUTINE	t	\N	0	5	1700	2026-01-18 21:16:24.563549+02	t
e6550d3c-3b88-4d84-812c-cb63ecb6f312	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Verify Wallet Services & Digi-Loans functionality		ROUTINE	t	\N	0	5	1800	2026-01-18 21:16:24.819588+02	t
1015d2e2-75b7-41df-ad71-c59c056434ea	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Check D365 server space and service health		ROUTINE	t	\N	0	4	1900	2026-01-18 21:16:25.07466+02	t
a07c8160-ac4f-4006-ab59-9498790c9625	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Implement approved change requests	From FlexiDoc Portal, Email, or Handover Notes	CONDITIONAL	t	\N	0	4	2000	2026-01-18 21:16:25.339747+02	t
e1243a13-61df-44b2-9057-89dcd11dcf9c	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 08:00	ICT & Digital	TIMED	t	08:00:00	5	5	2100	2026-01-18 21:16:25.594932+02	t
1509fb90-2ba5-4b6d-a372-fe61286dffc3	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 09:00	ICT & Digital	TIMED	t	09:00:00	5	5	2200	2026-01-18 21:16:25.866548+02	t
edb19431-c4fa-4da1-a565-6c1555f58f93	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 10:00	ICT & Digital	TIMED	t	10:00:00	5	5	2300	2026-01-18 21:16:26.121781+02	t
272ddf32-7c7f-437f-81f5-bf3ef2cb1949	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 11:00	ICT & Digital	TIMED	t	11:00:00	5	5	2400	2026-01-18 21:16:26.377221+02	t
336eb9e5-200e-4e9d-88d0-c29baf415b0d	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 12:00	ICT & Digital	TIMED	t	12:00:00	5	5	2500	2026-01-18 21:16:26.632755+02	t
d3916ecb-da41-48f3-97cc-ca7047cc2566	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 13:00	ICT & Digital	TIMED	t	13:00:00	5	5	2600	2026-01-18 21:16:26.888202+02	t
c857774b-dcc4-4644-904e-579b05b189cb	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 14:00	ICT & Digital	TIMED	t	14:00:00	5	5	2700	2026-01-18 21:16:27.143752+02	t
5d1e6184-ea07-4ea2-9af9-6dcc7b17f2e1	949b7329-a40b-4281-bed9-7fe5e3ca89b9	Share Systems Uptime Status via email & WhatsApp @ 14:55	ICT & Digital	TIMED	t	14:55:00	5	5	2800	2026-01-18 21:16:27.399605+02	t
1db36b1a-5d7b-49df-b09b-ba212fb065a3	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	Confirm RTGS status	RTGS payments are processed across 4 different servers before shipping out to payment destination. Your job is to ensure that the correct folders are mounted in the respective servers	ROUTINE	t	\N	\N	5	0	2026-02-14 18:17:00.411454+02	t
93726cff-3138-48ed-a499-2bcb12e7a12e	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	Attend to handover	Handover notes: Review pending items from previous shift	ROUTINE	t	\N	\N	1	1	2026-02-14 18:17:00.512708+02	t
c28f6fd7-48b8-4c7b-b12b-023e826280e3	21cf99ee-bdfd-43a9-bbdc-dde669aab884	UAT Sandbox	The UAT Sandbox is a test environment that mimics production as closely as possible. Specifically the UATAPP01 business day should always match production.	ROUTINE	t	\N	\N	5	0	2026-02-15 18:40:20.344729+02	t
3fba03b6-efb3-427f-a2f7-203d4ff1f50e	e67e5a68-e838-4729-b667-b39f0f9bd208	UAT01 Sandbox	The UAT01 Sandbox should mirror live. Run EOD Processes	ROUTINE	t	\N	\N	5	0	2026-02-19 16:12:09.969505+02	t
918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	e67e5a68-e838-4729-b667-b39f0f9bd208	IDC EOD Processes	Run all end of day processes	ROUTINE	t	\N	\N	5	1	2026-02-19 16:12:10.121273+02	t
601b52ff-163b-40ce-b62c-700cb546c3c0	e67e5a68-e838-4729-b667-b39f0f9bd208	Post EOD Reports	Generate Post eod reports for business processes	ROUTINE	t	\N	\N	5	2	2026-02-19 16:12:10.128562+02	t
26ce48b5-f4a7-4dba-8114-64dba402e176	886e8091-6bc1-4505-b395-5e295d5a26a8	Attend to handover notes	Tasks and issue that need attention from the last shift	ROUTINE	t	\N	\N	5	0	2026-02-23 01:25:49.759636+02	t
72b1576b-d7a9-42dd-8640-2fab52840fe2	886e8091-6bc1-4505-b395-5e295d5a26a8	Mobile-Billers backup	Database object backup	ROUTINE	t	\N	\N	5	1	2026-02-23 01:25:49.786263+02	t
0f262a8d-4a1b-4312-a13a-52fb6e4d653d	886e8091-6bc1-4505-b395-5e295d5a26a8	Confirm Reports generation completion.	Reports generation runs across two shifts. It completes during the night shift.	ROUTINE	t	\N	\N	5	2	2026-02-23 01:25:49.815884+02	t
47d610bf-91b1-49f1-9c61-ddc41dfcf425	f2fb65b6-b517-4606-b05e-48968132e99f	Attend to Night-Shift handover	Information, tasks, or issues handed over from the previous shift.	ROUTINE	t	\N	\N	5	0	2026-02-25 12:54:16.256273+02	t
aadc3878-b0f7-4649-b316-6c2adc90763b	f2fb65b6-b517-4606-b05e-48968132e99f	IDC & Core Systems	Core banking System	ROUTINE	t	\N	\N	5	1	2026-02-25 12:54:16.298923+02	t
455c9200-859a-4024-a11c-88161160f717	f2fb65b6-b517-4606-b05e-48968132e99f	RTGS & SWIFT Systems	Checking RTGS environment components	ROUTINE	t	\N	\N	5	2	2026-02-25 12:54:16.337116+02	t
2eb72bfc-4949-4e76-a7d8-81436bcabf11	f2fb65b6-b517-4606-b05e-48968132e99f	Postilion	Checking postilion integration environments	ROUTINE	t	\N	\N	5	3	2026-02-25 12:54:16.340306+02	t
8ec5a4e8-16c7-42f7-9812-1ba653782100	f2fb65b6-b517-4606-b05e-48968132e99f	Mobile & Digital Banking	Channel environments	ROUTINE	t	\N	\N	5	4	2026-02-25 12:54:16.341814+02	t
9ccefdde-180a-4998-aa38-e8a11f49100c	f2fb65b6-b517-4606-b05e-48968132e99f	Help Desk Issues (iSupport & Snow)	Change Request, and ticketing environments	ROUTINE	t	\N	\N	1	5	2026-02-25 12:54:16.342822+02	t
a03a4141-f0ff-453f-91a9-27a63ceaa1bc	f2fb65b6-b517-4606-b05e-48968132e99f	Other Services	Flexidocs, Self-service Account Opening, Robots, DigiLoans, StaffLoans, Notifications	ROUTINE	t	\N	\N	1	6	2026-02-25 12:54:16.344849+02	t
767595cb-223a-4b4a-b580-54e1ea732738	f2fb65b6-b517-4606-b05e-48968132e99f	Microsoft Dynamic 365	Confirm storage availability on D365 server and ensure the main services are functioning	ROUTINE	t	\N	\N	5	7	2026-02-25 12:54:16.346421+02	t
945f500f-3e91-449b-acd8-b85bb84043da	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	Mistake item {SKIP}	Attend to all Pending tasks from Morning Shift	ROUTINE	t	\N	\N	5	0	2026-02-25 13:46:33.76428+02	f
1e21e2ee-762c-4b00-aad7-18d0121f5208	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	Attending to Handover Notes	Attend to all Pending tasks from Morning Shift	ROUTINE	t	\N	\N	5	0	2026-02-26 09:15:59.795141+02	t
94d7d962-a032-494d-939c-a2b4ba4034e2	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	Postilion Monitoring	Use of Grafana Monitoring Interface - Postilion	ROUTINE	t	\N	\N	1	1	2026-02-25 13:46:33.805295+02	t
e4c0e5c3-249a-403f-8133-bf28e32eff53	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	Mobile & Digital Banking Platforms	Check Uptime of all digital Banking (MB, USSD, WhatsApp, & IB)	ROUTINE	t	\N	\N	1	2	2026-02-25 13:46:33.827871+02	t
e54f605e-b0b8-4e50-953a-1744c669038f	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	UAT01 Sandbox	The UAT01 Sandbox should mirror live. Run EOD Processes.	ROUTINE	t	\N	\N	3	3	2026-02-25 13:46:33.850361+02	t
027e2b6b-09af-43d2-a257-fd010be89517	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	IDC EOD Processes	Run all end of day processes	ROUTINE	t	\N	\N	5	4	2026-02-25 13:46:33.852935+02	t
33a83415-49ba-4192-a686-89a560baa8b9	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	Post EOD Reports	Generate Post eod reports for business processes	ROUTINE	t	\N	\N	5	5	2026-02-25 13:46:33.857447+02	t
\.


--
-- Data for Name: checklist_template_subitems; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_template_subitems (id, template_item_id, title, description, item_type, is_required, scheduled_time, notify_before_minutes, severity, sort_order, created_at) FROM stdin;
ff73a2b0-1621-487f-8ffa-7c52199c4348	1db36b1a-5d7b-49df-b09b-ba212fb065a3	Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points		ROUTINE	t	\N	\N	1	0	2026-02-14 18:17:00.445564+02
a749e940-41ce-45e4-a19e-e52c440c17ae	1db36b1a-5d7b-49df-b09b-ba212fb065a3	Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points		ROUTINE	t	\N	\N	1	1	2026-02-14 18:17:00.512708+02
4d24cc00-7100-4e27-b6d9-214a019ec50b	1db36b1a-5d7b-49df-b09b-ba212fb065a3	Verify RTGS folders are mounted on server 249: RUN df -h and confirm mount points		ROUTINE	t	\N	\N	1	2	2026-02-14 18:17:00.512708+02
d8a70d31-ed78-4d47-974f-a93d35bc5db5	1db36b1a-5d7b-49df-b09b-ba212fb065a3	Verify Outgoing/Incoming folders are populating: RDP into server 45, Open File Explorer and verify folders have latest files.		ROUTINE	t	\N	\N	1	3	2026-02-14 18:17:00.512708+02
5043bf89-ac68-4917-a182-eb60bb433ebf	1db36b1a-5d7b-49df-b09b-ba212fb065a3	Verify no pending/failed payments require action		ROUTINE	t	\N	\N	1	4	2026-02-14 18:17:00.512708+02
796d42e7-52b4-48ba-b6f2-3e70acc32e28	1db36b1a-5d7b-49df-b09b-ba212fb065a3	Confirm IDC & Digipay accounts extracts uploaded to Trustlink and in the correct format		ROUTINE	t	\N	\N	1	5	2026-02-14 18:17:00.512708+02
c089b79b-8da5-4e6a-b60f-bddfae7f98c6	c28f6fd7-48b8-4c7b-b12b-023e826280e3	Run the End Of Day process and confirm successful completion		ROUTINE	t	\N	\N	1	0	2026-02-15 18:40:20.357457+02
d40ccf5c-1de0-4039-a392-9c26cd14d0ed	c28f6fd7-48b8-4c7b-b12b-023e826280e3	Run the End Of Day process and confirm successful completion		ROUTINE	t	\N	\N	1	1	2026-02-15 18:40:20.382184+02
024a85d4-8440-441b-86fa-a6082ca7075e	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	Run EndOfDay		ROUTINE	t	\N	\N	1	0	2026-02-19 16:12:10.035566+02
258d1e22-64d0-4b97-b284-3ec27c18fc7e	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	Run StartOfDay		ROUTINE	t	\N	\N	1	1	2026-02-19 16:12:10.118203+02
a682709d-c1d7-466e-96df-55d322d2984f	3fba03b6-efb3-427f-a2f7-203d4ff1f50e	Test Branch signin		INFORMATIONAL	f	\N	\N	1	2	2026-02-19 16:12:10.119768+02
8231144b-f4d1-4670-8486-81383e7d7f9d	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	Run IDC Pre-EOD-Backup		ROUTINE	t	\N	\N	1	0	2026-02-19 16:12:10.12413+02
d5962c69-d7e7-4111-800a-2ae822b48ac1	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	Run TREASURY EndOfDay		ROUTINE	t	\N	\N	1	1	2026-02-19 16:12:10.124644+02
7cd13cd7-f715-4b13-9946-0a945a2a436c	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	Run IDC EndOfDay		ROUTINE	t	\N	\N	1	2	2026-02-19 16:12:10.125655+02
7517fc89-5a0a-4439-9402-2dcdde817c86	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	Run COLLECT EndOfDay		ROUTINE	t	\N	\N	1	3	2026-02-19 16:12:10.127392+02
1956c0f3-4c89-4f19-bd88-c11fe145435c	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	Run IDC StartOfDay		ROUTINE	t	\N	\N	1	4	2026-02-19 16:12:10.127392+02
707afb5f-39a9-41d2-a2a3-e09c85b0b787	918fe26a-4bfb-4dc0-ac74-6a3f2898eda8	Run IDC Post-EOD Backup		ROUTINE	t	\N	\N	1	5	2026-02-19 16:12:10.128562+02
1df12f21-ed5b-479f-8f0a-500040ae8388	72b1576b-d7a9-42dd-8640-2fab52840fe2	Confirm scheduled billers database backup completing		ROUTINE	t	\N	\N	1	0	2026-02-23 01:25:49.78866+02
cf7c8619-cd8a-4d3b-9fb7-e1fb9ed6236c	72b1576b-d7a9-42dd-8640-2fab52840fe2	Backup txn-vendor-integration db object		ROUTINE	t	\N	\N	1	1	2026-02-23 01:25:49.814344+02
678c682f-f79e-421a-ac55-2dce9ad300ab	72b1576b-d7a9-42dd-8640-2fab52840fe2	Backup txn-message-service		ROUTINE	t	\N	\N	1	2	2026-02-23 01:25:49.814995+02
09da2436-5689-4a07-8143-728f2dd5fd65	72b1576b-d7a9-42dd-8640-2fab52840fe2	Backup postgress		ROUTINE	t	\N	\N	1	3	2026-02-23 01:25:49.815884+02
cf494a00-4fa7-4a82-80df-7ec0f4e84965	aadc3878-b0f7-4649-b316-6c2adc90763b	Check all IDC services to ensure they are functioning as expected (e.g., OF Services).		ROUTINE	t	\N	\N	1	0	2026-02-25 12:54:16.299961+02
ed48a3b3-e1da-42d9-b030-e4ea85baefa5	aadc3878-b0f7-4649-b316-6c2adc90763b	Confirm system availability for branches		ROUTINE	t	\N	\N	1	1	2026-02-25 12:54:16.334589+02
9728eb17-316b-42a1-926c-89f8e1073f52	aadc3878-b0f7-4649-b316-6c2adc90763b	Check application storage: Hourly updates from disk monitor.		ROUTINE	t	\N	\N	1	2	2026-02-25 12:54:16.334589+02
6c7f1e9f-13ee-4f55-9445-2679fd8f4a98	aadc3878-b0f7-4649-b316-6c2adc90763b	Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)		ROUTINE	t	\N	\N	1	3	2026-02-25 12:54:16.334589+02
b121c443-6589-4bb3-8f78-fecdc8aea8f0	aadc3878-b0f7-4649-b316-6c2adc90763b	Confirm UAT environment status		ROUTINE	t	\N	\N	1	4	2026-02-25 12:54:16.336605+02
324cb5c6-2904-4a99-821e-ebc42b2cbb75	455c9200-859a-4024-a11c-88161160f717	Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).		ROUTINE	t	\N	\N	1	0	2026-02-25 12:54:16.337744+02
6ae6116b-90e5-4150-b07c-2d64bd72fec6	455c9200-859a-4024-a11c-88161160f717	Check and ensure RTGS folders are mounted on 0.249 (dh -h).		ROUTINE	t	\N	\N	1	1	2026-02-25 12:54:16.338788+02
4b4fc02d-c666-4d9f-8860-a5afe64599dd	455c9200-859a-4024-a11c-88161160f717	Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).		ROUTINE	t	\N	\N	1	2	2026-02-25 12:54:16.338788+02
62476d6c-4ee1-4561-b126-616a6a598491	455c9200-859a-4024-a11c-88161160f717	Attend to pending/failed/missing RTGS files.		CONDITIONAL	t	\N	\N	1	3	2026-02-25 12:54:16.338788+02
1ef58cc0-8b28-4a14-923e-6c310bcf9390	455c9200-859a-4024-a11c-88161160f717	Check if the RTGS acceleration is Disabled.		ROUTINE	t	\N	\N	1	4	2026-02-25 12:54:16.339797+02
800d7935-6324-4a42-9fe5-5da495becd91	455c9200-859a-4024-a11c-88161160f717	Ensure Outgoing RTGS payments are accumulating in output folders.		ROUTINE	t	\N	\N	1	5	2026-02-25 12:54:16.339797+02
084fd84d-a3d0-4482-bdf2-88b64c77fb45	455c9200-859a-4024-a11c-88161160f717	Ensure Incoming RTGS payments are not populating in incoming folders.		ROUTINE	t	\N	\N	1	6	2026-02-25 12:54:16.340306+02
ab4e1b4d-baab-4b78-9e64-7b8784a0c573	2eb72bfc-4949-4e76-a7d8-81436bcabf11	Check the Grafana monitor for AFC intellect uptime status		ROUTINE	t	\N	\N	1	0	2026-02-25 12:54:16.340306+02
34e96504-96d5-4efc-adb8-2daee85655ba	2eb72bfc-4949-4e76-a7d8-81436bcabf11	Report any exceptions on AFC Intellect Node (SAF Queue)		ROUTINE	t	\N	\N	1	1	2026-02-25 12:54:16.340306+02
078559c7-b82b-46c8-afc9-eb052e1a443e	2eb72bfc-4949-4e76-a7d8-81436bcabf11	Attend to ATM uptime status and post screenshots in ATM Groups.		ROUTINE	t	\N	\N	1	2	2026-02-25 12:54:16.340306+02
3084713d-5c26-4f26-8d1f-f9f3f790f786	2eb72bfc-4949-4e76-a7d8-81436bcabf11	Check if Postilion portal is available.		ROUTINE	t	\N	\N	1	3	2026-02-25 12:54:16.341814+02
30e2ce42-1066-42d6-ad22-5ed34adfee28	2eb72bfc-4949-4e76-a7d8-81436bcabf11	Pay attention to notifications from ARMAS.		ROUTINE	t	\N	\N	1	4	2026-02-25 12:54:16.341814+02
73e153eb-0c8f-4f8a-9877-1ce0abc9eb22	8ec5a4e8-16c7-42f7-9812-1ba653782100	Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.		ROUTINE	t	\N	\N	1	0	2026-02-25 12:54:16.342822+02
ecd1c667-d4af-4c41-bc2b-28667bcb329c	8ec5a4e8-16c7-42f7-9812-1ba653782100	Confirm Billers are up and running. (0.62)		ROUTINE	t	\N	\N	1	1	2026-02-25 12:54:16.342822+02
9b1f0f6d-c07f-4402-9b46-f3eb9d09bea9	8ec5a4e8-16c7-42f7-9812-1ba653782100	Check and ensure Wallet Services and Digi-Loans Services are functioning.		ROUTINE	t	\N	\N	1	2	2026-02-25 12:54:16.342822+02
8d81f529-55c3-402a-b145-657e7e58785e	8ec5a4e8-16c7-42f7-9812-1ba653782100	Monitor Internet Banking & DigiPay.		ROUTINE	t	\N	\N	1	3	2026-02-25 12:54:16.342822+02
2c1d99fc-1c1f-460d-8822-366069f4448e	8ec5a4e8-16c7-42f7-9812-1ba653782100	Confirm integration uptime status using balance enquiry on MB & USSD.		ROUTINE	t	\N	\N	1	4	2026-02-25 12:54:16.342822+02
6f8f872e-1623-4e47-9b67-ba812726ae38	9ccefdde-180a-4998-aa38-e8a11f49100c	Attend/follow-up and resolve iSupport requests.		ROUTINE	t	\N	\N	1	0	2026-02-25 12:54:16.344329+02
9c13b66c-f2c9-4ef6-ac18-8c9f7e657cf9	9ccefdde-180a-4998-aa38-e8a11f49100c	Attend/follow-up and resolve SNOW issues.		ROUTINE	t	\N	\N	1	1	2026-02-25 12:54:16.344849+02
6ea52944-c588-4314-9ffc-9b7827392207	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	Confirm Flexidocs (V1 & V2) systems availability.		ROUTINE	t	\N	\N	1	0	2026-02-25 12:54:16.345409+02
1e41164b-2c17-4d5b-979d-e8bfa65ca659	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	Ensure Self-service-account opening is up.		ROUTINE	t	\N	\N	1	1	2026-02-25 12:54:16.345409+02
d81f5f64-49bc-4fe1-9461-42c5b5b24fd6	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	Ensure robots are running.		ROUTINE	t	\N	\N	1	2	2026-02-25 12:54:16.345409+02
eeb85740-1a43-4ad8-a9cc-014724c6deb9	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	Ensure notification service is running. (1.106)		ROUTINE	t	\N	\N	1	3	2026-02-25 12:54:16.345409+02
36b8b9f9-0fe8-401c-9bfc-1bbe52f30b62	a03a4141-f0ff-453f-91a9-27a63ceaa1bc	Ensure customer DigiLoans and StaffLoans are up and running		ROUTINE	t	\N	\N	1	4	2026-02-25 12:54:16.345409+02
8e550a48-8459-4f31-9460-67a0bee4dfc0	94d7d962-a032-494d-939c-a2b4ba4034e2	Pay attention ARMAS emails for timeouts notifications		ROUTINE	t	\N	\N	1	0	2026-02-26 09:16:00.646752+02
a9e5650f-1531-4083-8f80-40283ec7acd2	94d7d962-a032-494d-939c-a2b4ba4034e2	Check Uptime status on Grafana (SAF QUEUE)		ROUTINE	t	\N	\N	1	1	2026-02-26 09:16:00.648382+02
85144156-e409-449f-964a-3dd5f01be2bd	94d7d962-a032-494d-939c-a2b4ba4034e2	Send Communication in relevant Groups if there are exceptions		ROUTINE	t	\N	\N	1	2	2026-02-26 09:16:00.651975+02
372cb3ff-2ce4-49c4-99f8-67e1b73f55f6	e4c0e5c3-249a-403f-8133-bf28e32eff53	Check Mobile Banking Services Uptime status by Performing Balance Enquiry		ROUTINE	t	\N	\N	1	0	2026-02-26 09:16:01.421484+02
64b775cf-5fe7-46b3-803a-3eb29a77fa3f	e4c0e5c3-249a-403f-8133-bf28e32eff53	Communicate in Relevant Groups if there are any Issues		ROUTINE	t	\N	\N	1	1	2026-02-26 09:16:01.42829+02
7cc3d2a3-6762-495c-a525-bbbfe32d30a1	e4c0e5c3-249a-403f-8133-bf28e32eff53	Check if Internet Banking Platforms are Up (DEB both Corporate and Retail)		ROUTINE	t	\N	\N	1	2	2026-02-26 09:16:01.429314+02
499f5fd6-a3d8-4991-ac57-299b3d108032	e54f605e-b0b8-4e50-953a-1744c669038f	Run EndOfDay		ROUTINE	t	\N	\N	1	0	2026-02-26 09:16:01.013458+02
ec463be9-8c4d-4cf8-94e9-5f757d96f08e	e54f605e-b0b8-4e50-953a-1744c669038f	Run StartOfDay		ROUTINE	t	\N	\N	1	1	2026-02-26 09:16:01.019251+02
c70f7108-45ca-44b9-b61c-370e38c28f27	027e2b6b-09af-43d2-a257-fd010be89517	Run IDC Pre-EOD-Backup		ROUTINE	t	\N	\N	1	0	2026-02-26 09:16:00.24548+02
37387774-52a3-42a6-ae3b-f4e17b1e45e8	027e2b6b-09af-43d2-a257-fd010be89517	Run TREASURY EndOfDay		ROUTINE	t	\N	\N	1	1	2026-02-26 09:16:00.267945+02
08a33983-f372-4a4a-bc77-72028027b967	027e2b6b-09af-43d2-a257-fd010be89517	Run IDC EndOfDay		ROUTINE	t	\N	\N	1	2	2026-02-26 09:16:00.269036+02
aef3958d-d169-4b16-9719-ede462548bb1	027e2b6b-09af-43d2-a257-fd010be89517	Run COLLECT EndOfDay		ROUTINE	t	\N	\N	1	3	2026-02-26 09:16:00.269632+02
b5a1a62a-5d88-495b-b064-13df2d1b00f0	027e2b6b-09af-43d2-a257-fd010be89517	Run IDC StartOfDay		ROUTINE	t	\N	\N	1	4	2026-02-26 09:16:00.269632+02
85752f23-7273-400a-a87d-2c4fbc158595	027e2b6b-09af-43d2-a257-fd010be89517	Run IDC Post-EOD Backup		ROUTINE	t	\N	\N	1	5	2026-02-26 09:16:00.270733+02
\.


--
-- Data for Name: checklist_templates; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.checklist_templates (id, name, description, shift, is_active, version, created_by, created_at, section_id) FROM stdin;
f2fb65b6-b517-4606-b05e-48968132e99f	MORNING-SHIFT	Core ICT and Banking Operations	MORNING	t	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-25 12:54:16.219315+02	\N
886e8091-6bc1-4505-b395-5e295d5a26a8	NIGHT	The night shift is mainly for monitoring, deployments, and database backup.	NIGHT	f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 01:25:49.722577+02	\N
2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	MORNING	Core ICT and banking activity	MORNING	f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-14 18:17:00.360838+02	7bd4144d-68d8-4ac3-897d-245941612daf
21cf99ee-bdfd-43a9-bbdc-dde669aab884	AFTERNOON-SHIFT-OLD	End Of Day + Backup + Reports Procedures	AFTERNOON	f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-15 18:40:20.282149+02	7bd4144d-68d8-4ac3-897d-245941612daf
949b7329-a40b-4281-bed9-7fe5e3ca89b9	ICT Operations Day Shift (Morning)	Official morning ICT operations checklist	MORNING	f	1	\N	2026-01-18 21:16:18.07163+02	7bd4144d-68d8-4ac3-897d-245941612daf
e67e5a68-e838-4729-b667-b39f0f9bd208	AFTERNOON	End Of Day Processes	AFTERNOON	f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19 16:12:09.925693+02	7bd4144d-68d8-4ac3-897d-245941612daf
a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	AFTERNOON-SHIFT	End of day processes	AFTERNOON	t	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-25 13:46:33.720112+02	\N
\.


--
-- Data for Name: department; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.department (id, department_name) FROM stdin;
1	ICT
2	Digital Transformation
\.


--
-- Data for Name: department_sections; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.department_sections (department_id, section_id) FROM stdin;
1	7bd4144d-68d8-4ac3-897d-245941612daf
1	3a4da78a-0a0b-4f6f-b06b-7544f46d9da5
1	eac885bd-66d5-42a1-a3e1-2988bca62727
1	a13a6988-6f3d-4c5a-a61d-581325ff0f09
1	9b565248-c624-4249-b5e9-1de2f3c4bc40
2	bab78605-c0c1-4261-81ee-52661b4753d1
2	78691452-6865-4da0-95ad-e675fd469e18
2	1de280bc-d5b6-454a-8390-59222065e895
2	d174eed9-7408-491e-8405-815f0b96d840
\.


--
-- Data for Name: gamification_scores; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.gamification_scores (id, user_id, shift_instance_id, points, reason, metadata, awarded_by, awarded_at) FROM stdin;
\.


--
-- Data for Name: handover_notes; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.handover_notes (id, from_instance_id, to_instance_id, content, priority, acknowledged_by, acknowledged_at, resolved_by, resolved_at, resolution_notes, created_by, created_at) FROM stdin;
2b33432c-20ba-4ab4-9317-4c01a3d8a876	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	76ef73e5-4f62-423d-92df-9c8dde6e26ac	Treasury EOD encountered an error on the second job. As the incident was repetitive and familiar, I went ahead and followed the steps laid out by Srinath Palleti. As a result the Treasury EOD jobs completed in under 10 minutes. To monitor Treasury performance. Reports generation initiated and still running. UAT02 Business Date 30 Jan 2026	4	\N	\N	\N	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 01:31:03.227263+02
6c283465-dc87-4508-aadd-d3594ea1bc60	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	3e04dadb-5423-4cd8-a0f8-c489bc35b4bd	LMS Module encountering issues. Users unable to access some of their base functions. The services and apis were restarted and the issue was resolved.	4	\N	\N	\N	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23 22:06:02.049121+02
14982a45-e411-4ca8-b4b0-4e5b135db768	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	f5aa320e-2452-4e65-bcee-ae7f432a1851	We have been having issues with our with channels due to VPN tunnel issues. Experienced downtime for almost 2hrs. Continue to monitor all services, integrations and channels (IDC integration, Postilion)	4	\N	\N	\N	\N	\N	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25 15:34:42.473599+02
\.


--
-- Data for Name: notifications; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.notifications (id, user_id, role_id, title, message, related_entity, related_id, is_read, created_at) FROM stdin;
e13c459e-92e4-422b-98b6-28272835fce7	\N	16491728-1075-4c3f-8905-e6e0974db8ae	⚠️ Checklist Item Skipped	Item 'Test Checklist Item' was skipped on 2026-02-21 (MORNING shift).\nReason: Test skip reason	checklist_item	0eab38bd-0b2c-4ccc-a1c2-c9c268d3e2cf	t	2026-02-21 01:28:32.622757+02
aba535bf-73f6-4096-9354-1bd342621c05	\N	16491728-1075-4c3f-8905-e6e0974db8ae	🚨 CRITICAL: Checklist Item Escalated	Item 'Test Failed Item' FAILED on 2026-02-21 (MORNING shift).\nIssue: Test failure reason\nRequires immediate attention.	checklist_item	beed52dc-f076-492e-8169-648a20d3aa0d	t	2026-02-21 01:28:30.324801+02
7d328fc8-793e-4025-9728-e58e6ed97282	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 zmalunga joined the shift	zmalunga joined the MORNING shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	fa5f2978-b941-41c5-8380-5d57ee92be3a	t	2026-02-21 13:36:10.78631+02
cd305420-f93a-4b45-9905-fcdac7d84688	\N	16491728-1075-4c3f-8905-e6e0974db8ae	Test Notification for admin	This is a test notification created for admin role	test	c92c2a53-5520-45db-bc8c-3f976f39bb68	t	2026-02-21 01:27:05.982821+02
5d527f44-8c28-4b46-9d7a-0f41e38e0de3	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 ashumba joined the shift	ashumba joined the MORNING shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	fa5f2978-b941-41c5-8380-5d57ee92be3a	t	2026-02-21 13:36:32.351932+02
d2a7cf55-8a3c-4a43-9f31-ea31002d541f	\N	16491728-1075-4c3f-8905-e6e0974db8ae	Test Notification for admin	This is a test notification created for admin role	test	d7b9a6cc-f9f2-4f11-b0e3-41870c042843	t	2026-02-21 01:28:27.634369+02
170020b2-75d8-4c7f-a397-a8dafb813bc2	\N	16491728-1075-4c3f-8905-e6e0974db8ae	⚠️ Checklist Item Skipped	Item 'Test Item' was skipped on 2026-02-21 (MORNING shift).\nReason: Test skip reason	checklist_item	546463bd-e42f-486b-ad06-e97be9db7b0c	t	2026-02-21 01:28:29.183396+02
49d2285e-a318-4040-b2e8-730639687493	\N	16491728-1075-4c3f-8905-e6e0974db8ae	✅ Checklist Completed - MORNING Shift (86%)	Shift checklist for 2026-02-21 (MORNING) completed by testuser.\nCompletion rate: 85.5%	checklist_instance	3064e736-dbe6-49aa-a543-2f3e03ab1328	t	2026-02-21 01:28:31.454317+02
39dcd839-2bf0-4813-b4fd-09054e7a97c4	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	👋 ashumba joined the shift	ashumba joined the MORNING shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	fa5f2978-b941-41c5-8380-5d57ee92be3a	t	2026-02-21 13:36:31.101938+02
d7c31fca-8ca6-4dcb-9d10-103fa653ef9b	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 zmalunga joined the shift	zmalunga joined the AFTERNOON shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	68e7c6ff-2453-490c-b86d-b1979aefbf9d	t	2026-02-21 16:04:54.388338+02
3b32043e-7fc7-4c8b-bf9d-2564cbcd0fdc	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	👋 ashumba joined the shift	ashumba joined the AFTERNOON shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	68e7c6ff-2453-490c-b86d-b1979aefbf9d	t	2026-02-21 16:05:31.05105+02
121659bf-dd04-492d-adad-afa49bf4da50	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 ashumba joined the shift	ashumba joined the AFTERNOON shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	68e7c6ff-2453-490c-b86d-b1979aefbf9d	t	2026-02-21 16:05:32.179931+02
f2521b3c-40a7-4b6c-96c8-f2f456812b57	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 ashumba joined the shift	ashumba joined the AFTERNOON shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	68e7c6ff-2453-490c-b86d-b1979aefbf9d	t	2026-02-21 16:05:31.806141+02
0a759aed-bb92-413b-840c-9f2602685685	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 zmalunga joined the shift	zmalunga joined the AFTERNOON shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	68e7c6ff-2453-490c-b86d-b1979aefbf9d	t	2026-02-21 16:04:54.035309+02
bb69cf02-34bb-481b-aff9-53ee527943ab	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 ashumba joined the shift	ashumba joined the MORNING shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	fa5f2978-b941-41c5-8380-5d57ee92be3a	t	2026-02-21 13:36:31.934025+02
b8a22c88-703b-4d7b-b9bf-9b8eeb10b6ac	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 zmalunga joined the shift	zmalunga joined the MORNING shift checklist for 2026-02-21.\nTeam collaboration is now active.	checklist_instance	fa5f2978-b941-41c5-8380-5d57ee92be3a	t	2026-02-21 13:36:10.382482+02
7a6bcee4-4a06-4c96-99ba-3c9c847c8c4a	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	⚠️ Checklist Item Skipped	Item 'Test Checklist Item' was skipped on 2026-02-21 (MORNING shift).\nReason: Test skip reason	checklist_item	0eab38bd-0b2c-4ccc-a1c2-c9c268d3e2cf	t	2026-02-21 01:28:32.238314+02
9ecd2507-1fda-4207-a07f-c48676a03cdd	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	✅ Checklist Completed - MORNING Shift (86%)	Shift checklist for 2026-02-21 (MORNING) completed by testuser.\nCompletion rate: 85.5%	checklist_instance	3064e736-dbe6-49aa-a543-2f3e03ab1328	t	2026-02-21 01:28:31.084614+02
938df0df-6e47-4af4-9f5c-d4f98758d87c	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	🚨 CRITICAL: Checklist Item Escalated	Item 'Test Failed Item' FAILED on 2026-02-21 (MORNING shift).\nIssue: Test failure reason\nRequires immediate attention.	checklist_item	beed52dc-f076-492e-8169-648a20d3aa0d	t	2026-02-21 01:28:29.928655+02
0d1353d8-f52e-4825-97a4-99ec6774d666	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	⚠️ Checklist Item Skipped	Item 'Test Item' was skipped on 2026-02-21 (MORNING shift).\nReason: Test skip reason	checklist_item	546463bd-e42f-486b-ad06-e97be9db7b0c	t	2026-02-21 01:28:28.775839+02
be9c7f3e-244d-4f7d-8e00-60fbf7adeac0	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	Test Notification for manager	This is a test notification created for manager role	test	186bfd26-90d7-4d5b-a22c-cad0b613f31c	t	2026-02-21 01:28:27.22616+02
c5933077-b7f4-4ea6-b982-5156e02dc0db	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	Test Notification for manager	This is a test notification created for manager role	test	ce3e1bbb-03bc-4136-9b84-a44469e923c1	t	2026-02-21 01:27:05.590865+02
c90b9b9c-e545-4b96-85b7-b0b72052bad6	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 ashumba joined the shift	ashumba joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 18:04:44.790043+02
49c550e9-87fb-428b-ab41-3d9a165746a8	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 ashumba joined the shift	ashumba joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 18:04:44.551679+02
c9f68afd-3899-4f7b-bb5d-5520b93da965	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	👋 zmalunga joined the shift	zmalunga joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 21:46:17.866075+02
09ad57c6-e24a-45df-8e1d-b1b90d7f699c	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 zmalunga joined the shift	zmalunga joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 21:46:19.041269+02
fe51c7ba-797c-4d74-883a-661a654044f1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	👋 jchirawo joined the shift	jchirawo joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 22:11:06.414811+02
3195c2b6-d200-4639-94d3-c4fea132fd79	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 jchirawo joined the shift	jchirawo joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 22:11:07.910149+02
adfc2e41-6fb4-41fa-8abc-b1cd28161d49	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	Handover Note Received	New handover note (Priority: 4)	HANDOVER_NOTE	2b33432c-20ba-4ab4-9317-4c01a3d8a876	t	2026-02-23 01:31:03.275643+02
d2a734fa-8ff0-4c49-94d5-9730adbdc673	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 zmalunga joined the shift	zmalunga joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 21:46:18.641441+02
9313d3a3-e116-4323-a7c6-d80cfd8ca7dc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:28.207404+02
91566ce9-ff1d-486e-aa62-b78df1c2a5ee	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:30.270094+02
25714576-4fea-4241-98c0-7bd1d20267cf	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	Handover Note Received	New handover note (Priority: 4)	HANDOVER_NOTE	6c283465-dc87-4508-aadd-d3594ea1bc60	t	2026-02-23 22:06:02.062779+02
4fe69520-9696-4028-ae5a-b942560c6370	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:07.21576+02
560a61cf-3dda-4442-b60c-a6eb76a294dc	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:09.806661+02
b68a4eaa-268a-48de-a3fa-cc23e81f5f43	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been in_progress by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:18.692392+02
b1882f87-25b9-4ea4-b317-b1f53d9f006d	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been completed by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:33.222059+02
40212ff5-675d-4a63-92ac-635dd67bd1c8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been in_progress by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:18.267817+02
be004ae4-f802-4cd6-84d6-df6287406a05	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been completed by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:32.848627+02
f075a475-6d57-46a0-9fb3-2bb8f7138f9d	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been in_progress by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:20.334232+02
fa7ecd24-bb60-4413-8ad6-05d510329c97	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:29.103305+02
6bbf9a7c-c04c-40d6-a6c2-42b9c1584232	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:08.206575+02
3700f358-0aa9-46e5-9408-0b9974577604	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points' has been in_progress by jchirawo.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	5b95006a-4ee9-42f2-8433-9f2a906fc076	t	2026-02-24 11:22:11.811108+02
f2767f7e-26b5-453f-af02-574fb49a3cd8	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points' has been in_progress by jchirawo.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	5b95006a-4ee9-42f2-8433-9f2a906fc076	t	2026-02-24 11:22:12.231864+02
c1827c18-1ae6-4035-aee6-b34c3fa9181f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:06.695298+02
f436f755-9fe2-4107-bf2c-adef9fb5baee	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points' has been in_progress by jchirawo.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	5b95006a-4ee9-42f2-8433-9f2a906fc076	t	2026-02-24 11:22:13.868333+02
c35e1c06-3ead-4de1-a0f0-78a2e9ed43e3	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been completed by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:34.82625+02
281ee39f-e97b-44f8-81ee-89c41400a14c	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	👋 jchirawo joined the shift	jchirawo joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 22:11:06.81327+02
204ac4e8-a04e-4f0a-9ee2-13ecd967ae4a	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been completed by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:33.62676+02
fc065825-4928-4d95-8f1b-7f4dc81ce486	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been completed by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:34.022427+02
de349a9f-3cc3-4a07-b6f2-693206dea9db	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:14.253649+02
1369e009-ae04-4c5a-b1e0-574ac6ed6da2	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:21.95121+02
05f74211-5fdd-4122-a79c-08ad0ccda52a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:31.740499+02
1902657d-cdab-4583-8c43-23cb1e2b86c7	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:39.998763+02
e43397c8-bbec-45b9-ab09-a39504983a0a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:56.818947+02
acb2026f-9c00-464d-8219-cf9706700b25	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:48.329393+02
b83a76ed-a71d-411d-9732-70151599a6ec	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:38.602362+02
86fd2491-090d-48a8-af4e-42d9ea4ad1f7	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:29.900922+02
2a2d08b5-6888-4131-b323-6deeb44ad2ea	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:06.397682+02
93361417-ecd8-4c85-9f9a-4bd67cc3c823	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:06.79672+02
76467a18-3040-4505-91bd-78e3e5dc22a0	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:07.717047+02
7bc9f12b-b8ab-4984-808f-8577a581b4ee	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-24.\nTeam collaboration is now active.	checklist_instance	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	t	2026-02-24 11:17:09.297968+02
14cf8d61-8456-4e5e-a56a-decff9633f97	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:40.933785+02
b9f1d325-5b24-4dc1-b084-f48998386789	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:48.084045+02
8bc4ac50-b835-4b77-accb-a365e3ce8adf	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:35.16934+02
8948c6b3-5893-4bb3-85ca-a704d941607a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:31.209806+02
63690777-685a-4fb0-ad0c-f2288cd0bb30	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:36.064763+02
bf28e811-fb3e-4d4e-b523-01933cd330e0	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:32.840297+02
dd7909af-ba10-44f6-b179-dffdeac261ab	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:26.75474+02
e6c1ba45-7fda-4708-b77b-a5fb6f519538	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:17:56.860937+02
fa759363-9f62-4d78-bee0-8142c4bcad1f	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Ensure robots are running.	Subitem 'Ensure robots are running.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:48.761659+02
ad7a9b5b-859f-423d-837b-6c4b8bf5acb6	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Ensure robots are running.	Subitem 'Ensure robots are running.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:44.139976+02
22ad2353-6972-4fe1-bc2f-320a2af3ca63	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:17:57.879921+02
890267ba-af89-462b-bc57-723d7d2121bb	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:36.809749+02
f9dc7d9e-3e98-46fd-b894-e4022c5b6466	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:28.632027+02
7e4c0bb6-d06a-4843-b4de-1e2857973b65	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:22.918515+02
88ab81d6-f4de-44c5-b058-49ba7e9608aa	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:18:01.511794+02
2c2cda58-b7fd-42d1-ae10-b4bd9f4b7ac0	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:53.7779+02
7a6dfd60-5edc-4133-9f74-1e81d34b8b58	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:27.024189+02
58f52b25-282c-4863-84ef-5c21a047f811	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:29.666566+02
f134f1e8-5baf-4828-844e-895085ee7379	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:23.938725+02
bf25f538-7e43-41c6-b7ba-542290c57f22	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:18:02.65199+02
853b8714-8685-448d-a36d-4467e316e8d6	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 jchirawo joined the shift	jchirawo joined the AFTERNOON shift checklist for 2026-02-22.\nTeam collaboration is now active.	checklist_instance	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	t	2026-02-22 22:11:07.556223+02
73861deb-1082-455f-a418-a08eebfe8ea8	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:27.404739+02
8c2ff308-8526-4384-a72a-bf56ad2a09d8	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:27.804947+02
cbda6bdd-56b2-4a75-ae2a-b799e81b85c3	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-23.\nTeam collaboration is now active.	checklist_instance	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	t	2026-02-23 11:13:28.653058+02
629aec59-4be1-46c6-b4ee-a8409131d6d4	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been in_progress by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:19.110463+02
ab82b807-3ceb-49aa-9414-f52966812ecc	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been in_progress by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:19.497728+02
321295f8-63e8-4d2e-8642-25e45e186a7b	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been in_progress by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:19.923101+02
ead6c7fe-926a-46f5-bb99-6978ea5b1919	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:05:04.150266+02
c4556db1-c0ab-4b09-8aa2-516694588e30	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:05:04.550643+02
bc3c0a30-c47f-44bc-abf9-4cc6da0cb903	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:07.698032+02
9daab7b3-295d-4aaa-8bba-d40ef0fdddee	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:07.947856+02
310db249-7804-484a-a57c-33910f064139	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 112: RUN df -h and confirm mount points' has been completed by ashumba.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	t	2026-02-24 11:20:34.433643+02
bc3f212a-cce4-426f-9710-85be797588fd	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points' has been in_progress by jchirawo.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	5b95006a-4ee9-42f2-8433-9f2a906fc076	t	2026-02-24 11:22:12.621941+02
09977ae7-7fef-49b3-9ff1-da5b327885f7	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points' has been in_progress by jchirawo.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	5b95006a-4ee9-42f2-8433-9f2a906fc076	t	2026-02-24 11:22:13.05252+02
faff4a2b-d8fe-4511-a9a4-c2a5f305aa2a	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points	Subitem 'Verify RTGS folders are mounted on server 113: RUN df -h and confirm mount points' has been in_progress by jchirawo.\nChecklist instance: 5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1\nThank you for your participation!	subitem_action	5b95006a-4ee9-42f2-8433-9f2a906fc076	t	2026-02-24 11:22:13.443361+02
90bb13b4-9aa1-4e67-a4ad-8c373d92e38a	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:05.154752+02
03f4b46f-463d-4ac4-864b-87742abd7c8d	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:05.53374+02
931fff14-f187-42a3-9a12-2eb5a9781b66	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:05.917438+02
cb0d3a6e-969d-4dcd-a4a9-5f5c64157fd6	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:06.297632+02
23614ed4-bf19-4002-8797-3cd217746440	\N	1c0379a3-d179-43f0-a36f-dac6733f7d3e	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:07.473127+02
280a3d25-62e2-4ef2-9278-245ecce82ee5	\N	16491728-1075-4c3f-8905-e6e0974db8ae	👋 jchirawo joined the shift	jchirawo joined the MORNING shift checklist for 2026-02-25.\nTeam collaboration is now active.	checklist_instance	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	t	2026-02-25 15:03:07.946138+02
31cc4662-d764-49dd-8062-74f43cb64c5e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:27.999448+02
66470432-9cb4-41b3-ad9f-1a70abdcb645	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:28.365897+02
d1b5aa36-db63-46dd-bf1a-a0a5027915e0	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:28.72336+02
abd2afd5-2db8-4111-bbe0-f911851a1c3f	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:29.148859+02
ab37e33d-0d4d-4141-9738-f0c1d2176dd3	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:47.008779+02
f98b572b-7886-445f-8eec-64ef6e427347	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:29.514605+02
de90019d-7609-454b-8840-1eb8de722a0b	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:29.869746+02
552061be-04e8-43f5-b872-b79eade289b8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:35.779291+02
e448317d-f81c-4aab-8a93-06cfb177bda5	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:36.107424+02
54ecb39d-0c52-4a83-ae10-40b766baa414	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:36.532455+02
b0d734a8-2494-4bbc-a179-1155719f78c0	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:36.895689+02
4a2c76f1-4c01-4cca-97ea-aff397fee509	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:37.246018+02
09eebed1-12a6-4bb3-8823-d697e35f817d	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check all IDC services to ensure they are functioning as expected (e.g., OF Services).	Subitem 'Check all IDC services to ensure they are functioning as expected (e.g., OF Services).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	7b6753a5-790f-4ede-a8b6-1e0cba97374f	t	2026-02-25 15:04:37.609678+02
075970cc-0ca5-48d5-9dd2-dd86c8e44d2d	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:04:54.722875+02
b40cf62a-7c57-4fd5-8643-f50607d3311e	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:04:55.059344+02
e81e738d-d3e5-463e-bfb0-ffdd9381739c	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:04:55.425351+02
9a1e6a1b-32c8-4738-930d-e0d89d5bcdfa	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:04:55.759632+02
d7163bfd-ac7c-493b-b3aa-7a477da62cab	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:04:56.133921+02
8f1a077d-d30f-4355-bd0c-ba2507474341	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:04:56.523501+02
9f9eb62d-4203-4bd9-82d1-447ffb416175	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:05:02.709364+02
abf824f9-acaf-455d-826b-94c38ab27735	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:05:03.07001+02
900005de-8085-4fca-8522-2bc21ea7eddb	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:05:03.428053+02
d3766d59-59ea-4dce-ab40-60449138f7e7	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Confirm system availability for branches	Subitem 'Confirm system availability for branches' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	22a3f1f3-0bf3-4720-8de1-d10402d71b99	t	2026-02-25 15:05:03.773049+02
7ee49bae-bedf-4b07-a9bc-1266a0ea660a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:12.497736+02
3bd83ee0-02fe-41bc-baba-efc2f873f86a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:12.850639+02
03e32c65-c143-439b-9a4f-5d2fab142a80	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:13.192528+02
ec4a4d71-954d-4a28-af8b-97bba0bc6b30	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:13.517647+02
4eda3137-7fab-4d28-8c99-5ad3e1ee7c52	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:13.885218+02
ed806d05-ea8c-4528-bd85-5a7f0577d9d2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:20.232205+02
310ef2e4-5214-4bc8-9bd3-04341913125f	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:20.583802+02
fc8bdfe7-bc6c-4a2a-a23b-42a272283571	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:20.929951+02
2e39bbd2-cf19-4caf-b2d8-03d4c5df4694	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:21.259784+02
2d7e0de5-a3c6-48fb-9dc0-2bd368757511	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check application storage: Hourly updates from disk monitor.	Subitem 'Check application storage: Hourly updates from disk monitor.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	t	2026-02-25 15:05:21.59897+02
46bdbd31-6318-4914-b5e8-ee15b1b3e2b0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:29.775201+02
5f302bf9-fb12-4859-9a44-8ca4fd810c48	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:30.165598+02
f4b865c5-7a73-4ff2-9cd0-d92544ecc173	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:30.605318+02
30d039d5-be11-41bc-ac7a-dbd0e7eab13e	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:30.970743+02
cadc02f8-863f-4104-a25c-0e3e39b659ce	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:31.378418+02
e0bcccf4-e69f-41a5-ab6b-5145926666fc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:38.216914+02
5f5e6ba8-dec3-429e-b726-0ae31472e25a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:21.620292+02
e8a41b56-e301-4f42-8f30-db93d2975e99	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:22.136433+02
71982f4d-062a-4b00-bcd6-0e23002295af	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:38.944434+02
6a99afcd-8fbc-49ef-baad-7accf4ee7057	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:39.270011+02
71f1064d-e4cf-4c12-9988-0bef7c801494	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)	Subitem 'Confirm whether SMSs alerts and OTPs are moving (CAE logs & sms_gateway 0.182)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	t	2026-02-25 15:05:39.64576+02
e8c9065a-5268-450b-b25f-a0f419c07dbd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:46.661669+02
341e1ec5-5ea6-4b81-b5fc-f476ce03dd70	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:47.340902+02
185bf144-09e2-44e2-81be-4fec5d6fa585	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:47.68408+02
d774befe-621d-448e-b23a-8e99c6279feb	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:48.007354+02
55f24ef0-182f-4cd8-a8f7-0cbd0ba937c0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:55.154606+02
7cfd1f7b-b5a3-4d11-a7b6-bc4a3a5e1ae8	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:55.50397+02
f7359ccd-ce73-4b9d-86ca-cd5902285b9a	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:55.823182+02
327caf22-8ee2-4135-98f8-300198fd0c00	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:56.154433+02
1275962e-977f-4d15-9f39-fad30c9a746a	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Confirm UAT environment status	Subitem 'Confirm UAT environment status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	73fd3cda-3e6a-4110-95a1-ebe959362d48	t	2026-02-25 15:05:56.479322+02
6a85d4d9-61b4-45fb-9fc1-b90b0298d6c8	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:29.495796+02
ed46d451-76b8-4ca2-bfc8-1cf86f5fbf79	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:29.857112+02
d15ed169-4d1f-47ae-afb2-ad6b7e93dde1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:30.18357+02
76691db8-2a22-4a2f-bc85-99bdb23d746b	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:30.554216+02
ec8f40b4-cd92-47fa-a54a-1b7ed2f88ebd	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:30.90843+02
702b0dd1-67e4-47de-a095-28c580d4c8c6	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:31.238511+02
7f78b16b-0ee2-40cb-bf92-f5ab39ce2989	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:37.348716+02
039fb322-8779-4706-8524-54485358ac2a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:37.72442+02
892fab70-9bdf-4756-959f-66c770f64385	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:38.09005+02
2a6ef350-d692-4670-8565-1fdfd3dad0ea	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:38.426173+02
c2ad2950-7617-4974-a11c-781ed4db73c7	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:38.783698+02
9368aea4-f792-4296-a993-268e6c8c8f18	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:36.576874+02
e60adbfa-36b2-4232-9d68-06b003792362	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).	Subitem 'Check and ensure RTGS folders are mounted on IDC Application Servers.(df -h in 1.112 & 1.113).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1b97f8be-b0a8-4721-bdbf-5841c39481bc	t	2026-02-25 15:06:39.17929+02
9b08bfd3-e1fe-40f4-bc09-e30f8b51163e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:06:49.517672+02
a8ae6bd5-fb76-4a7e-b7fb-c2f2c3650f9e	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:06:49.891273+02
e9789bab-b8f9-4956-a36e-3f0823d3d28e	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:06:50.254647+02
d7129405-778b-44fa-bd63-5247b50157dd	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:06:50.746094+02
800d9895-4f67-4e47-a84b-eee93a458385	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:06:51.126004+02
ff6a0128-06dd-46c6-8a21-f7b8b81fb522	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:06:51.509288+02
c8a77ec1-c941-4c41-a2b2-117e2264facd	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:07:38.261782+02
26f16de9-84be-47a3-86d1-075947d22fc4	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:07:38.611537+02
f74884f0-c9bc-495e-8582-7cbe0c79b6ae	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:21.878551+02
51766e38-983e-484f-b48c-fce4950005db	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:07:38.961799+02
822ba036-c985-4e8d-8a7c-de54006e17a4	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:07:39.361576+02
efae6c6e-94ea-43c8-a268-05112d40e3f0	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:07:39.673191+02
015ecd9b-228d-45f0-b625-a67a251846a6	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check and ensure RTGS folders are mounted on 0.249 (dh -h).	Subitem 'Check and ensure RTGS folders are mounted on 0.249 (dh -h).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	754626d5-3e9f-473d-9941-f0af57c0e600	t	2026-02-25 15:07:39.98437+02
51a646e7-d357-4f21-868c-f546fb655c97	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:46.223402+02
ca5ec34d-61e6-4a99-8c4f-39accccb89b2	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:46.557402+02
6495ca1a-509b-4783-baa9-400049b225b9	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:46.894308+02
d8fc233c-a72d-492b-af0e-7be4ce223b28	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:47.242553+02
78165023-5975-47a6-9426-8181c1bb9b2f	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:47.559205+02
7457f2d0-5e6e-4c7b-a335-46142d8db401	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:47.88884+02
ad10e53c-f7a9-439d-817a-9d3a2b9fc0e1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:55.511523+02
26c2969d-ac05-4f7d-b575-d257f38efd02	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:55.862357+02
abffa5f1-e451-4717-99f4-5a2eba800cca	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:56.217037+02
f9e59cc9-ed92-4edd-9bfd-6b6750345121	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:56.561666+02
729fe4c0-6bb2-435f-8330-8c412467c40e	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:56.889444+02
2652c232-7ff9-425d-b53c-4621f12461c8	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).	Subitem 'Work on the All-Accounts List (IDC and DigiPay) and upload in the Trustlink STP Folder (0.45).' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	62cdb183-fb29-46de-929e-c1b359692f84	t	2026-02-25 15:07:57.244631+02
4ad42759-78b6-4566-a292-5fed4a81b6f2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:07.167614+02
8543a21b-6f61-4121-81f9-a173c24a5292	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:07.45407+02
64af2fe9-40e5-4f11-be9e-6133cdaf3c7c	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:08.194027+02
0f035b88-c3e2-4faa-bc11-adc82c890e04	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:08.458556+02
9c765b61-885e-4ea6-be02-9fa613a22018	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:12.917037+02
8c43ac85-e17c-42f5-9278-826f605cfb9a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:13.158467+02
8940dc00-8934-4de7-9ce0-be559c162b41	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:13.408068+02
8e569bea-4d27-482f-b0ba-ebc1af044c3e	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:13.658277+02
6fc56900-6c39-4fc8-8bae-4cb48678a931	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:13.934207+02
5ac61f21-07ec-45da-9672-5b6eff38b2da	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Attend to pending/failed/missing RTGS files.	Subitem 'Attend to pending/failed/missing RTGS files.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	89110614-8636-4ef3-8fb8-374b7b0e67c7	t	2026-02-25 15:09:14.293524+02
9544dd4b-b0cb-48e2-a915-64ce07705a85	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:27.296419+02
ad4c9233-4103-4460-b62b-d5310ce22892	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:27.545086+02
2fa908a0-7d18-4c8b-b6ba-d692b48b9db4	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:27.821328+02
f668d002-9f0b-459b-a888-51a92528695d	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:28.089656+02
2f57b71b-924e-4ae4-b6ff-97af083d5b39	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:28.338237+02
5b87d5f1-c4fd-4ad0-a1b3-1d83124ee4a4	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:28.593314+02
09c1d76c-1f9e-40be-a728-e747e56a1b94	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:32.962503+02
52f4ccc8-b752-477f-94b0-04ff1b434c88	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:33.206246+02
60f27948-d5e9-47ce-8ca3-ab23cb587017	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:33.447245+02
e316123b-f0ce-470c-a3b7-ede1a1cc7d04	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:33.696024+02
86db601c-1fc8-4cc8-a3f6-cd972e56f2e9	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:33.965318+02
9750701c-dfe8-4788-bbd6-0b381b8192ba	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check if the RTGS acceleration is Disabled.	Subitem 'Check if the RTGS acceleration is Disabled.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	a8ade57b-b2a9-45eb-9828-35777cd2050a	t	2026-02-25 15:09:34.198906+02
389c10f4-3d33-47c5-9326-d042f9a6bd6a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:47.783573+02
89eaaf49-b9d1-47ed-a9ac-b87dcdbf9007	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:48.040356+02
cd2905ef-8d34-4c37-bd9b-5f85f65edfcd	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:48.293422+02
f222697b-9e8e-427d-af63-82bd136ddb77	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:48.553027+02
17ff4d97-cf3d-4f2d-9dcf-27cdaaa2ff6a	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:48.817134+02
cda7ccf2-0a2e-4bec-8dcb-30ec41c1b49d	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:49.053922+02
78e20010-659e-4e5e-ad2e-e05491dd02a2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:53.578686+02
68d6303d-8d2e-442f-acd9-7db314e78d80	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:53.875453+02
016e8f1e-5372-41b1-90ae-75572954b85d	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:54.133892+02
624495f9-96e5-4649-908a-acf29165b7b0	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:54.37623+02
7a140c93-c0f0-4a38-8db7-34392283adeb	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:54.659986+02
42283e8e-bf35-4759-ad2d-2474711596cd	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:34.965743+02
3f9bf931-a0c6-485a-a301-1c5fe8726df0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Ensure Outgoing RTGS payments are accumulating in output folders.	Subitem 'Ensure Outgoing RTGS payments are accumulating in output folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	33ba885a-3175-4bb3-8a10-0dd183f4191a	t	2026-02-25 15:09:54.935869+02
ffff3bdd-ad87-417f-b411-e4adc9ce9232	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:04.60276+02
9f35d8f3-9f5e-4ab2-af84-4f378a4ee7cc	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:04.875744+02
8a5485bc-f212-454a-ab5d-b7eb6dddd807	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:05.142763+02
1dddb717-5479-4e6e-b4d4-4a2eb5d3e798	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:05.413579+02
756c0787-f7cf-4431-bd36-aa5a046d8ef3	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:05.679941+02
712b2356-c052-45cb-9074-ed73de2da1ee	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:05.930303+02
d3699971-241c-4929-860c-5755b2a0f34a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:10.379175+02
26389a38-c5a3-4736-9f63-21f43e4f14ab	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:10.627062+02
89dff6a8-bff9-4389-b900-52c0606af824	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:10.889736+02
4b7cd1ff-f592-44d3-b500-c69cd20fe422	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:11.24926+02
3593d451-5846-4015-b0a2-5f88613a594c	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:11.520933+02
b1683109-c5af-4ece-95fa-22bc8244c42a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Ensure Incoming RTGS payments are not populating in incoming folders.	Subitem 'Ensure Incoming RTGS payments are not populating in incoming folders.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	9411dae5-51b8-4271-bf35-1b0dd8c9727b	t	2026-02-25 15:10:11.803253+02
48de8cc0-9056-4216-ad80-4e4a4308521a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:28.967812+02
e99f2186-b459-4d68-9704-3adaeebb4104	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:29.224532+02
15bd81aa-e329-4cc3-a2e0-0e27ccbfb6cf	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:29.49439+02
a12ce514-05fa-409b-a23e-94dcfd638b6f	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:29.841293+02
122dd094-0da5-4412-a21e-0cfe1609df1d	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:30.107429+02
6c11a520-b79f-4974-afa0-bd0c4be656fc	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:30.370587+02
488131a6-cefe-475c-ab31-61237264d978	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:34.695507+02
d63fd379-eddb-4bfe-a011-e53b3bf3e5c1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:35.236419+02
36f34df6-7e61-4cb9-870b-f8a23913ac64	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:35.500747+02
71289594-c1e6-4dec-a6e9-abeb8b9a70ba	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:35.749705+02
9838c3b5-d0d0-419e-af8a-3e84acb26880	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check the Grafana monitor for AFC intellect uptime status	Subitem 'Check the Grafana monitor for AFC intellect uptime status' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	df9d43cd-56b2-47c8-b8a2-961949364be0	t	2026-02-25 15:12:36.016753+02
67d8eecf-66cb-441e-9bc9-bc33ac5cd2ad	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:42.049867+02
5818e89d-7075-4818-a979-bfe26094068a	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:42.300719+02
a6804dac-dd53-47ed-b961-38085c30e479	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:42.539284+02
55d4b3c3-c6cc-42e2-ae34-7ef7c6f5b0be	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:42.800775+02
ac2a34e3-955f-40a8-bc8f-1c428fb8aac9	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:43.044265+02
eca86004-bbc4-4ce0-927c-bc20fc2765e0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:43.294037+02
c1ec7329-5f47-44dd-8808-94d87848d4cc	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:46.717411+02
6470e3b5-b17a-4198-8eb4-03b56a727f0f	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:46.960533+02
f58aa550-2c09-451a-ad36-3e59788a3465	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:47.200793+02
228dc819-8771-47d7-b34f-4bfc48585207	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:47.454044+02
a89a7133-5e42-4959-80dc-459a0d85fedf	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:47.710085+02
aa02a201-be31-4e68-af59-9bb8fc6defd0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Report any exceptions on AFC Intellect Node (SAF Queue)	Subitem 'Report any exceptions on AFC Intellect Node (SAF Queue)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	t	2026-02-25 15:12:47.96182+02
5f703b36-e6c8-4369-bfb1-c135fa986494	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:07.313858+02
7066d12e-3317-451a-b885-2a673142c2d2	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:07.606678+02
5d7cb762-e92d-431a-a8df-87f14232ffbd	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:07.879186+02
dae3cc45-1a5a-47cb-a47a-0bfa461eeab5	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:08.150059+02
80d40149-c226-4156-b92b-aa508919c5f4	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:08.506604+02
d695bf6c-85d5-4e46-a4bd-4c11f5c42e61	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:08.771595+02
15550f6c-0778-42b5-8774-909068e8870c	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:13.538775+02
281e20e4-320b-437a-be45-b4517d296a69	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:13.806298+02
0ab48ed3-d9de-43e5-a66a-dc49c67b6c1e	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:14.049908+02
75ee1d26-6f47-46ed-88a2-9a2d379058b0	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:14.307364+02
4ceb662b-08a8-4adf-b2b6-0db0fb06ff85	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:14.56964+02
b38ab8f9-5a4e-4a9b-89c5-599ab1359613	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Attend to ATM uptime status and post screenshots in ATM Groups.	Subitem 'Attend to ATM uptime status and post screenshots in ATM Groups.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	ad6c7784-afd1-41c8-a638-178411bba7b7	t	2026-02-25 15:13:14.83459+02
89c39a3d-0b4e-4c81-b70d-d2afeeb7b5fe	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:21.360019+02
1d9e6283-16f5-48ea-8a37-09325bab045b	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:22.423299+02
0ab6bbb7-1cb4-40dd-92be-f2c5df969725	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:22.678261+02
161ab12e-689f-4ee1-9f4e-66edee736c82	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:27.033112+02
f018481f-0e6f-471d-9fda-bd3918e3d035	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:27.269532+02
2321e8c5-967a-4ea3-b887-4dbfb7577a73	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:27.516418+02
ecb0dfb9-50d4-4740-bae0-fc7798572e6c	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:27.757341+02
7c38e676-bda3-4634-83c8-a5c0466cfc84	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:28.020215+02
bd372781-e77e-4737-8c59-4103e703350a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check if Postilion portal is available.	Subitem 'Check if Postilion portal is available.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	d7662e18-f88e-41c1-95d5-03c89ce6a944	t	2026-02-25 15:13:28.28671+02
67e6c598-e902-493d-8015-dbac24f5be9b	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:35.9734+02
1ec2c051-db0d-49b6-a5fd-472b7b9ee5e3	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:36.337926+02
aa8d45e4-6288-4f4f-a3cf-b34412d677e6	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:36.576791+02
136e1ae4-814d-4c6b-b35a-590dc4b13a84	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:36.823767+02
96765bef-a7f4-467f-9d52-0e0ccedcf058	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:37.096356+02
1b69a9f3-679d-4024-95e4-0e8c799785a8	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:37.369486+02
d3999de4-f8c0-4308-8eb5-107aee02ed73	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:42.074699+02
c025610f-925e-474a-b2a6-7a69f7b3df88	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:42.338995+02
0c9640d2-9aa1-4fc6-9002-9d039cfccab9	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:42.592776+02
d1876f66-f757-4284-9ef0-2b58ca00b8f8	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:42.865138+02
264bda53-232d-47bd-9745-ef7b68c3b57b	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:43.112496+02
d6592922-f9f6-4ad6-b13e-cb974fe236d9	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Pay attention to notifications from ARMAS.	Subitem 'Pay attention to notifications from ARMAS.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	t	2026-02-25 15:13:43.372073+02
f9671dd1-f194-4c68-8abd-a566fe041ea2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:06.558434+02
1afabeb6-975a-4db2-ad4c-2d82461b57ec	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:06.817468+02
da08ab16-c24a-4b44-ae66-4218a16f1aa1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:07.064544+02
88fb9da3-22b8-469d-9097-552cdd2ab956	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:07.312971+02
bd9f68c9-1d35-4b2f-8ad0-435fd7fa2849	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:07.551791+02
e2e80898-e09e-44e0-8e2d-515c8d5c277d	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:07.808566+02
22775696-ba22-47e7-8903-d87b49b08dc3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:11.263046+02
9f977f3c-b285-4616-8f55-e3a7d4b76a77	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:11.527651+02
8cd613b0-1528-48dd-a33a-0015567d90f9	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:11.76261+02
73405917-6cfc-4e9c-8fa7-c8166aae9365	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:11.999894+02
28b44abe-2d66-459b-bbf9-d22198bdfd32	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:12.266599+02
b924f081-265e-4cec-9bdd-787f66d1b2ba	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.	Subitem 'Check and ensure both USSD, WhatsApp Banking and Mobile Banking app services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fa487243-31ae-4432-ac13-5a0b31a41cb5	t	2026-02-25 15:14:12.531746+02
4d86d56a-8498-4fce-baaa-e789d5d3906a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:19.653712+02
8dd421e9-3f03-4615-b68d-5f72c1c2d6fa	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:19.917574+02
5bbbdbd4-5949-4858-a5d0-052ea9dfdc70	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:20.188122+02
7cf3f514-c780-4e76-aa6f-9cb334d9aafb	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:20.433956+02
0041a343-d05f-40eb-8123-cd73502598ed	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:20.700095+02
cafda144-18f5-49cf-b1cc-dbfaba16aae5	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:20.957599+02
8ea54f4c-97ce-40f7-971d-857a39c2f144	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:24.370476+02
9fec5203-bddf-4ed6-a073-1a0ba418e3cc	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:24.630763+02
83669539-d547-4514-a9d4-b607fbf8c179	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:24.859092+02
3ee271c8-d73f-4e9d-a813-90f11f2171ce	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:25.113992+02
392593d0-5811-43e4-a13e-46ed7a216910	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:25.378906+02
050e629d-54ce-4b82-bff0-6a80b6837a86	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Confirm Billers are up and running. (0.62)	Subitem 'Confirm Billers are up and running. (0.62)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	t	2026-02-25 15:14:25.638111+02
bd6d6e6e-4c91-4576-a6af-e81f3ec05a59	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:32.608178+02
75dc6b73-2076-4a1d-af73-76d7f3b32a4e	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:32.873511+02
bc2e6ef0-4f8d-48fc-a69c-6279104c21cf	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:33.114082+02
de7d92a9-93e9-44f3-b676-4a94d25e75f8	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:33.356077+02
b120f1bd-50ec-4593-b646-837c60cb9e73	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:33.614404+02
67ec8185-6691-4272-b44c-a925c9215f3f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:33.858363+02
d4ac205c-0e36-4f34-9e94-084e0fc50cb6	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:38.349098+02
31f28eea-4283-4d42-b20f-94fd0b8d19fc	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:48.581124+02
8a6357dd-d815-4ec5-8a50-84ee04a97d9d	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:38.606647+02
992c68d7-48e1-4d3e-9eb6-ac74873b5889	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:38.877225+02
0628fb6e-6fae-4930-9dd5-92d90d14a54c	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:39.139069+02
b70eff09-1a92-44f7-87ce-83b58558ea07	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:39.386445+02
846066e0-174f-448d-968c-5f993043dd67	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Check and ensure Wallet Services and Digi-Loans Services are functioning.	Subitem 'Check and ensure Wallet Services and Digi-Loans Services are functioning.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	133bf704-6f26-4510-8e9c-887300748937	t	2026-02-25 15:14:39.632266+02
5a85eca9-073e-453a-bc2c-779239bd4548	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:45.786197+02
759daf69-b0b2-4062-b904-f6fb6bc7eb84	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:46.053925+02
f1e61e2b-5bf8-4a0e-aaab-718b68b0e1f6	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:46.30883+02
c98f0dc6-b54b-49d8-b67a-fa4d226a8395	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:46.581897+02
32566651-2cdf-4969-b377-b29b8d16cc7b	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:46.847721+02
4b1e275b-9773-447b-be61-4bf1869148c0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:47.111125+02
e28e59b9-67ca-445d-8045-e71b9e15b374	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:51.620331+02
6b12e1b4-a3c1-463d-a9b3-e59bbfd41ee6	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:51.851225+02
a569f9d9-4118-4497-9ad8-794991efdedc	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:52.203569+02
2f3ff1ea-384b-46d8-a6b0-34228b882bb4	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:52.453712+02
91e45dfc-ba67-48b8-bb4b-d5ea256f560d	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:52.715119+02
f3a0e5fc-5fbf-485b-b376-a9ea787f7d00	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Monitor Internet Banking & DigiPay.	Subitem 'Monitor Internet Banking & DigiPay.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	59106da3-58d2-4ff2-babe-1dce0f815ec3	t	2026-02-25 15:14:52.983055+02
4d85c15c-e812-4448-a33c-7467a06cf4c2	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:14:58.841999+02
f7444c77-3984-4989-b66a-335ed7ac454e	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem In_Progress - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:14:59.113408+02
63432d78-1939-48c3-81fd-a41164b879cf	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:14:59.349822+02
84ccab3c-9170-4868-88c1-8feac1dba3a7	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:14:59.627811+02
b9a3f2d1-7375-4cb4-bff3-c261dcfdb908	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:14:59.883842+02
4b9c3067-0cfe-4cd5-98e7-51ed5351fcff	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:00.145708+02
4c792589-9d16-4ab5-b230-794f432c9b7e	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:04.369615+02
42153f58-0692-46d2-a4fa-f72c5d83ae5d	42578c5c-8c58-4fdb-a090-90f581fa6b7c	\N	🔸 Subitem Completed - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:04.61263+02
24864f25-ab14-4861-ba89-2b272629eb4f	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:04.844759+02
c5e2f48d-5523-4a35-9fd7-e109b0210639	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:05.082511+02
acc80367-7848-46d8-996d-37741effe1b2	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:05.346699+02
b13bb3b1-32ad-40f3-b9a3-693810c54d80	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Confirm integration uptime status using balance enquiry on MB & USSD.	Subitem 'Confirm integration uptime status using balance enquiry on MB & USSD.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	fc9f65b7-1c0d-490a-af59-273fe1f06742	t	2026-02-25 15:15:05.598957+02
8414cf34-0112-4a17-b901-37fac6a2d28a	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:34.899865+02
9869ae1d-1192-4adf-b9ac-41f643e2f796	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:54.844269+02
7888c916-97a5-469d-ac4a-257bdbe21308	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:35.439598+02
2402194c-28c8-4a9e-a49c-9f811769036b	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:35.694619+02
d756e6db-5461-4745-bd5c-d289db515a1a	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:35.949727+02
9cea84cf-419d-4a0f-8ed5-856427dbf9e2	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:36.18142+02
97357f89-9048-4e1e-81d0-27a310bfcf38	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:40.695756+02
9e8c864f-da44-472b-ad91-366bc18d8b85	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:41.183559+02
a19bc0da-fdc6-4d88-8adf-0075486b1940	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:41.451863+02
7c8c6037-7545-45c0-bdcd-6da4371a1101	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:41.711968+02
b0f07b36-63d7-4097-937d-5cb724d3bb83	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Attend/follow-up and resolve iSupport requests.	Subitem 'Attend/follow-up and resolve iSupport requests.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	dd870f20-d032-41d6-9f36-030123168758	t	2026-02-25 15:15:41.962599+02
d35cdca0-29d8-46a6-8c39-487c5c559489	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:47.815906+02
846f1c97-e622-4e3c-b715-e097ee62ebee	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:48.340163+02
6e8fe8d3-017d-4ee6-a9b6-13715c6805be	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:48.829915+02
d0609c73-2437-4b68-9568-76f84f609be0	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:49.066785+02
a4a1d8df-1c21-461a-a197-2972f7f4a980	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:53.523888+02
416ba446-8824-4a00-974f-895e01c34845	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:54.036192+02
d884efa5-5999-4ce1-bb8c-5f0b55e0b395	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:54.311376+02
430f2837-973d-44fb-a19e-b2b5b97970d0	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Attend/follow-up and resolve SNOW issues.	Subitem 'Attend/follow-up and resolve SNOW issues.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cb5f524a-6210-492b-9555-b9aaab05cc87	t	2026-02-25 15:15:54.573283+02
179c4a17-1246-41bd-8703-732cf1b07690	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:27.270084+02
aa07c8e6-041a-47ee-966a-018df1536de4	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:27.526654+02
95da7d02-dc48-490f-9714-f9e89a4a9701	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:27.787112+02
754fef6e-cf20-4752-828f-171d529360b5	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:28.045239+02
bcd28143-4023-4bf7-b1b4-94029b2484a0	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:32.572293+02
14601e99-5d2e-4fc4-9b31-05fdc2150bee	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:33.086599+02
2bf94dd7-1e44-487b-b4b8-da13d31fe599	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:33.344397+02
250be572-5473-41ac-bf0c-e6482b6ac4c5	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:33.607488+02
301a4f81-c932-495f-966c-103f6f85abcf	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Confirm Flexidocs (V1 & V2) systems availability.	Subitem 'Confirm Flexidocs (V1 & V2) systems availability.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	c6e1713e-f34d-4a63-8be1-7a19549e33b5	t	2026-02-25 15:16:33.858979+02
8501d81b-d747-4cc8-8307-b7a19c09c001	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:30.953009+02
0e8c2719-036b-4997-a836-7d9548c1dc7a	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:31.448718+02
e5a308b9-363f-4a79-8ff9-55fa1ef5e473	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:31.692541+02
3a4485a7-eed3-455a-afeb-80bf46595723	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:31.957029+02
f56a8ce2-6707-489c-a5f6-1410e4c5d355	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:32.203626+02
587f662a-ac51-49eb-a3fd-5d1b46295160	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:35.804171+02
ea86ef84-413e-467b-a969-8c32b21c41be	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:36.326284+02
29ee8f6b-ae2e-4f53-8ea4-19c44ca1a26a	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Ensure Self-service-account opening is up.	Subitem 'Ensure Self-service-account opening is up.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	1044852e-d3da-49b6-b1d2-df5a044c7631	t	2026-02-25 15:17:37.074784+02
bbdcd47e-42bf-4e59-a7b1-724102e7c474	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Ensure robots are running.	Subitem 'Ensure robots are running.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:43.879409+02
98e4de4b-7de9-45ee-ab15-b0f4af61f4c0	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Ensure robots are running.	Subitem 'Ensure robots are running.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:44.399517+02
565bc6e7-9787-458f-ab02-6b897dcc7f09	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Ensure robots are running.	Subitem 'Ensure robots are running.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:44.6354+02
baabe0f7-2b95-4c69-8553-88cf9c707e97	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Ensure robots are running.	Subitem 'Ensure robots are running.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:44.873761+02
07cac99c-e9af-4083-b425-7faf3f2c523e	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem In_Progress - Ensure robots are running.	Subitem 'Ensure robots are running.' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:45.133572+02
d9b6f427-220f-4f18-8593-984fd22f54ff	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Ensure robots are running.	Subitem 'Ensure robots are running.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:48.524308+02
7a24a557-c0d5-4d0e-adee-48041b8c3f4f	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Ensure robots are running.	Subitem 'Ensure robots are running.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:49.026593+02
699337e6-8de2-4b93-9257-6004d7588c2c	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Ensure robots are running.	Subitem 'Ensure robots are running.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:49.260308+02
407b3915-74b9-474f-b5cb-8f1dffc6fc4b	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Ensure robots are running.	Subitem 'Ensure robots are running.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:49.519354+02
5dd60446-3744-4b06-a582-81755a27cd22	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	\N	🔸 Subitem Completed - Ensure robots are running.	Subitem 'Ensure robots are running.' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	08f8b70f-8f35-4ad3-809b-e548aa56ae80	t	2026-02-25 15:17:49.758691+02
b147bbb8-2992-4bb7-92fe-9befd8e1ae45	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:17:56.622251+02
68323208-6f21-401a-97d9-aa880de8a3ea	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:17:57.122014+02
9139c2cf-534e-44b9-9e26-0c1a7da81e1b	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:17:57.355942+02
64316e09-2f99-4bbe-861f-6d2472a553b2	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:17:57.618554+02
4e67a367-ac54-4045-9710-3a345722cb16	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:18:01.263735+02
fa546db1-c252-4ced-893a-3d57f18bb67e	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:18:01.762067+02
4c7fb1d6-9228-4f95-8d0e-10fbd883ea9a	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:18:02.031639+02
1279e457-2fff-491f-b832-69d41187783d	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Ensure notification service is running. (1.106)	Subitem 'Ensure notification service is running. (1.106)' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	cbc305ef-7534-4f4a-99fd-f28cb19749fc	t	2026-02-25 15:18:02.390535+02
377c3fb0-5ec3-4537-bcab-70aca0b03179	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem In_Progress - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:22.662107+02
ea18a0bf-e287-4a48-979e-6f4692b2c833	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem In_Progress - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:23.178205+02
9bf4a263-d2e9-48ba-9dc4-4eeed863cb8b	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem In_Progress - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:23.423329+02
7444734c-0ef7-4dd1-ba9e-c73449432944	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem In_Progress - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been in_progress by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:23.670527+02
853a07a4-f7cf-421d-ab57-dda3acf0b337	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	🔸 Subitem Completed - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:28.39293+02
4e5e9e3f-c958-4d63-8729-80c4865ec8b6	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	\N	🔸 Subitem Completed - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:28.885172+02
69c58702-d42f-40da-81f8-cec55549574a	17d5e39a-e211-41cf-ad3f-1516a581c133	\N	🔸 Subitem Completed - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:29.151265+02
6322b71a-1e2c-47a8-a363-86aa5e2af569	96c2e457-4a66-48ab-9f09-646d229c55c9	\N	🔸 Subitem Completed - Ensure customer DigiLoans and StaffLoans are up and running	Subitem 'Ensure customer DigiLoans and StaffLoans are up and running' has been completed by zmalunga.\nChecklist instance: 9830d7e6-b0c8-4b0d-9623-c4f9523f581b\nThank you for your participation!	subitem_action	70a0cc9d-6f46-4468-8815-cc8168a3fb07	t	2026-02-25 15:18:29.407058+02
\.


--
-- Data for Name: ops_events; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.ops_events (id, event_type, entity_type, entity_id, payload, created_at) FROM stdin;
bab7b7ae-0636-4b8d-aca4-f4477062c411	CHECKLIST_CREATED	CHECKLIST_INSTANCE	2fe240c2-e966-4f7f-acf9-d5f9192e0880	{"shift": "MORNING", "timestamp": "2026-02-06T12:27:10.826658+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-06", "created_by_username": "ashumba"}	2026-02-06 14:27:11.124609+02
1aae6344-ae23-4fd5-8a0a-18d79336e43f	ITEM_IN_PROGRESS	CHECKLIST_ITEM	0a366f3b-f74e-4df2-84f8-50a7d06b7050	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "2fe240c2-e966-4f7f-acf9-d5f9192e0880"}	2026-02-06 15:10:46.579205+02
f96aaf6b-80ac-4974-ac02-52e5b444d38f	ITEM_IN_PROGRESS	CHECKLIST_ITEM	a782ec4d-9138-41d0-bd8c-54076a47bdc5	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "2fe240c2-e966-4f7f-acf9-d5f9192e0880"}	2026-02-06 15:12:25.59943+02
fb55102d-8e41-44d7-89f0-18b9526b6fcd	ITEM_IN_PROGRESS	CHECKLIST_ITEM	f6b05d1a-2a39-4a2b-8c41-4b939f52e79a	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "2fe240c2-e966-4f7f-acf9-d5f9192e0880"}	2026-02-06 15:22:58.15612+02
f6591a4c-fab6-4d0c-a5f2-d5b4a6de2491	ITEM_IN_PROGRESS	CHECKLIST_ITEM	346a59e9-60af-4a0f-9fcd-10e5cd3ef269	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "2fe240c2-e966-4f7f-acf9-d5f9192e0880"}	2026-02-06 15:33:22.480536+02
607439eb-1985-4e6b-8234-917b529dbca4	ITEM_IN_PROGRESS	CHECKLIST_ITEM	c2fc8bd1-9ed5-4972-a9b4-5c7d432f8f52	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "2fe240c2-e966-4f7f-acf9-d5f9192e0880"}	2026-02-06 15:34:05.36049+02
2a67c27d-a51c-49bd-a7ec-1e70c8154f13	ITEM_IN_PROGRESS	CHECKLIST_ITEM	2461598e-b183-4772-8338-e0fda14d1f5b	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "2fe240c2-e966-4f7f-acf9-d5f9192e0880"}	2026-02-06 19:31:38.119548+02
1ea869f7-5c75-4e80-8d77-cee4e85ec0ae	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	2fe240c2-e966-4f7f-acf9-d5f9192e0880	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-06T17:45:42.602843+00:00", "checklist_date": "2026-02-06"}	2026-02-06 19:45:42.977329+02
8e2c82ce-8805-48fa-a83f-3200bbc96cce	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	2fe240c2-e966-4f7f-acf9-d5f9192e0880	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-06 19:45:43.897165+02
f8fed6e5-e476-46cb-909e-ada5c4e26d55	CHECKLIST_CREATED	CHECKLIST_INSTANCE	487da13a-da3c-4b1d-adc2-b40f6839e394	{"shift": "MORNING", "timestamp": "2026-02-07T06:22:44.586905+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-07", "created_by_username": "ashumba"}	2026-02-07 08:22:44.907028+02
555c9198-6d13-4108-b873-39947ff4eaf0	CHECKLIST_CREATED	CHECKLIST_INSTANCE	487da13a-da3c-4b1d-adc2-b40f6839e394	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-07"}	2026-02-07 08:22:45.76976+02
b93e8dd6-a419-4ec2-9ad1-86e9c1ab7846	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	487da13a-da3c-4b1d-adc2-b40f6839e394	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-07T06:23:37.829273+00:00", "checklist_date": "2026-02-07"}	2026-02-07 08:23:38.142749+02
fe1a423f-ffd1-4140-a58f-cc7b7e774e32	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	487da13a-da3c-4b1d-adc2-b40f6839e394	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-07 08:23:39.097391+02
f6d982a4-b2ff-4b71-8724-bd67e81ff5a8	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	487da13a-da3c-4b1d-adc2-b40f6839e394	{"shift": "MORNING", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "timestamp": "2026-02-07T21:54:43.793927+00:00", "checklist_date": "2026-02-07"}	2026-02-07 23:54:44.12951+02
7f2a2854-5249-454f-bb94-fc9a9b4c09a0	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	487da13a-da3c-4b1d-adc2-b40f6839e394	{"user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga"}	2026-02-07 23:54:45.054228+02
fbf657f2-d1e8-422a-b9f7-8e2aaa352d8f	ITEM_IN_PROGRESS	CHECKLIST_ITEM	c33dad2c-c04c-410d-a340-64a7e636fe71	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "487da13a-da3c-4b1d-adc2-b40f6839e394"}	2026-02-07 23:55:32.073296+02
2850fc99-1b9f-4475-9216-ced02543bdae	CHECKLIST_CREATED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"shift": "MORNING", "timestamp": "2026-02-08T11:11:16.369048+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-08", "created_by_username": "ashumba"}	2026-02-08 13:11:16.721999+02
8e2bdfff-d677-435b-872b-f2c5dcd8b0b9	CHECKLIST_CREATED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-08"}	2026-02-08 13:11:17.674593+02
7542f22f-6423-4aa4-bfef-026444214b24	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-08T11:11:32.050632+00:00", "checklist_date": "2026-02-08"}	2026-02-08 13:11:32.418088+02
0119decb-cd90-4123-a796-2d0ab360edfe	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-08 13:11:33.335983+02
adc50123-7113-4b15-9a6e-64ab9084d60e	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"shift": "MORNING", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "timestamp": "2026-02-08T17:22:50.073245+00:00", "checklist_date": "2026-02-08"}	2026-02-08 19:22:50.515396+02
3f4ab7df-0293-4d42-a5c1-68a7ad2c3610	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga"}	2026-02-08 19:22:51.817607+02
f6c83e4b-fced-49b7-8abc-52c959610afd	ITEM_IN_PROGRESS	CHECKLIST_ITEM	9cb55f65-f804-4de7-abe8-81c4b13051c0	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "4482e0f0-848c-4b65-9a19-ab3f8002770a"}	2026-02-08 19:23:41.141696+02
da5f03db-1948-4438-a08e-0b9db6c3e1a2	CHECKLIST_CREATED	CHECKLIST_INSTANCE	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	{"shift": "MORNING", "timestamp": "2026-02-09T08:01:11.566692+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-09", "created_by_username": "ashumba"}	2026-02-09 10:01:11.885639+02
6e9793b3-e8cb-44c4-87e5-9b4c0a219f7f	CHECKLIST_CREATED	CHECKLIST_INSTANCE	d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-09"}	2026-02-09 10:01:12.84495+02
5bed9849-6b86-4815-806a-ff67568560ff	ITEM_IN_PROGRESS	CHECKLIST_ITEM	7c225065-bc1e-4c20-9890-cae6c46813b6	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792"}	2026-02-09 11:10:52.328714+02
9b520475-d28f-45db-9d4e-c0f371aad8d0	ITEM_COMPLETED	CHECKLIST_ITEM	7c225065-bc1e-4c20-9890-cae6c46813b6	{"timestamp": "2026-02-09T09:11:22.542320+00:00", "item_title": "Share Systems Uptime Status via email & WhatsApp @ 07:00", "instance_id": "d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-09 11:11:22.887101+02
8034a318-600f-4b23-a98f-1f90c554d22d	ITEM_COMPLETED	CHECKLIST_ITEM	7c225065-bc1e-4c20-9890-cae6c46813b6	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792"}	2026-02-09 11:11:23.744295+02
f7798a0f-c058-4125-95db-86642084c53a	ITEM_IN_PROGRESS	CHECKLIST_ITEM	01e20784-f15e-4cc0-934e-0de2ece874b3	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "d3ebb7cf-d74c-4f5f-85d0-a3d35e2e0792"}	2026-02-09 11:11:56.200191+02
1baf4fd2-dc95-4e14-9744-4cb0d882ae1a	CHECKLIST_CREATED	CHECKLIST_INSTANCE	6ae1d606-2a12-44c5-8359-93c52e027356	{"shift": "MORNING", "timestamp": "2026-02-10T09:52:56.071492+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-10", "created_by_username": "ashumba"}	2026-02-10 11:52:56.406017+02
8fc453f2-1df2-480f-81c6-846dca38e2f1	CHECKLIST_CREATED	CHECKLIST_INSTANCE	6ae1d606-2a12-44c5-8359-93c52e027356	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-10"}	2026-02-10 11:52:57.965208+02
afee9e17-ae90-4e51-9a70-dc7804e4989c	ITEM_IN_PROGRESS	CHECKLIST_ITEM	966c8310-0eab-4727-b6ff-daf48aeae197	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "6ae1d606-2a12-44c5-8359-93c52e027356"}	2026-02-10 13:12:37.641779+02
d36bd4b2-8fce-4406-8e54-981fa01b7a1c	ITEM_COMPLETED	CHECKLIST_ITEM	966c8310-0eab-4727-b6ff-daf48aeae197	{"timestamp": "2026-02-10T11:13:05.228179+00:00", "item_title": "Share Systems Uptime Status via email & WhatsApp @ 07:00", "instance_id": "6ae1d606-2a12-44c5-8359-93c52e027356", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-10 13:13:05.544902+02
46f7919c-742d-458f-8367-55d5d76b3be9	ITEM_COMPLETED	CHECKLIST_ITEM	966c8310-0eab-4727-b6ff-daf48aeae197	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "6ae1d606-2a12-44c5-8359-93c52e027356"}	2026-02-10 13:13:06.447158+02
c12cb8b6-155f-475a-a04e-3071b00d6c21	ITEM_IN_PROGRESS	CHECKLIST_ITEM	c1bf3258-1ea1-408d-93cb-cc7f6bd126aa	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "6ae1d606-2a12-44c5-8359-93c52e027356"}	2026-02-10 13:13:27.910508+02
0011f3f8-ad54-47a2-8518-ab69a78bc1c6	CHECKLIST_CREATED	CHECKLIST_INSTANCE	c8fc3940-327a-4bd3-b1d3-81037eb061fc	{"shift": "MORNING", "timestamp": "2026-02-11T05:21:46.905761+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-11", "created_by_username": "ashumba"}	2026-02-11 07:21:47.230975+02
ccf76a81-a4db-4de8-b807-ca5949a5d546	CHECKLIST_CREATED	CHECKLIST_INSTANCE	c8fc3940-327a-4bd3-b1d3-81037eb061fc	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-11"}	2026-02-11 07:21:48.192809+02
ebb46d60-a21f-486f-9c85-d532639b8ee9	CHECKLIST_CREATED	CHECKLIST_INSTANCE	621e6294-8436-4496-8fdb-4c18c29b227a	{"shift": "MORNING", "timestamp": "2026-02-13T13:26:52.303339+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-13", "created_by_username": "ashumba"}	2026-02-13 15:26:52.692192+02
d82e56e6-2687-4bf5-ae2e-262436ce5dc3	CHECKLIST_CREATED	CHECKLIST_INSTANCE	621e6294-8436-4496-8fdb-4c18c29b227a	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-13"}	2026-02-13 15:26:53.837782+02
8190f589-75cf-4b23-bd49-f262650c850f	ITEM_IN_PROGRESS	CHECKLIST_ITEM	1827f9fd-276a-485d-a3f8-42763e6ad566	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "621e6294-8436-4496-8fdb-4c18c29b227a"}	2026-02-13 15:27:55.118737+02
2b7c96ab-dc1e-4f9b-bf47-c24d835a5346	CHECKLIST_CREATED	CHECKLIST_INSTANCE	03a079fd-78c9-4199-b3f4-f906cf9e83b6	{"shift": "MORNING", "timestamp": "2026-02-14T00:58:29.681253+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-14", "created_by_username": "ashumba"}	2026-02-14 02:58:30.206793+02
6a4fbda4-7c5c-484f-81d4-07db182ab3c1	CHECKLIST_CREATED	CHECKLIST_INSTANCE	03a079fd-78c9-4199-b3f4-f906cf9e83b6	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-14"}	2026-02-14 02:58:31.729945+02
78a5e33d-e10d-43df-9c1b-0a9a8c44315c	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	949b7329-a40b-4281-bed9-7fe5e3ca89b9	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "ICT Operations Day Shift (Morning)"}	2026-02-14 14:00:53.369204+02
8b427936-c0e5-4082-94d7-64f76cc1e85a	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	949b7329-a40b-4281-bed9-7fe5e3ca89b9	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "ICT Operations Day Shift (Morning)"}	2026-02-14 17:26:54.509434+02
b39205bb-5f8d-46ed-9758-ebc3aadafe95	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	949b7329-a40b-4281-bed9-7fe5e3ca89b9	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "ICT Operations Day Shift (Morning)"}	2026-02-14 17:27:31.708983+02
6913a51d-489f-49d7-ae9d-9620ff4fe656	TEMPLATE_CREATED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "item_count": 2, "template_name": "MORNING-SHIFT"}	2026-02-14 18:17:00.783755+02
3f804e8a-dbda-45bf-afbe-9aa48a1021df	CHECKLIST_CREATED	CHECKLIST_INSTANCE	120cce13-900a-4a3c-a901-dbb5283e38a2	{"shift": "MORNING", "timestamp": "2026-02-14T16:17:47.370097+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-14", "created_by_username": "ashumba"}	2026-02-14 18:17:47.615338+02
660bc8a7-c544-45cd-90d7-e0f3645facef	CHECKLIST_CREATED	CHECKLIST_INSTANCE	120cce13-900a-4a3c-a901-dbb5283e38a2	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-14"}	2026-02-14 18:17:48.285517+02
76d73ef0-754d-46fc-86e5-aea38d595523	ITEM_IN_PROGRESS	CHECKLIST_ITEM	f25df3eb-3ba5-490c-b52d-9da0e4fd5748	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "120cce13-900a-4a3c-a901-dbb5283e38a2"}	2026-02-14 18:18:06.743866+02
a17550d7-b7bb-4ceb-bce1-67befdc6268f	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "MORNING-SHIFT"}	2026-02-15 02:22:33.622201+02
5414e6ad-0dbf-4488-9a1b-f3236b2c21ef	CHECKLIST_CREATED	CHECKLIST_INSTANCE	ae288aec-a727-40cd-9a27-e80c1f73cfd4	{"shift": "MORNING", "timestamp": "2026-02-15T01:30:14.033004+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-15", "created_by_username": "ashumba"}	2026-02-15 03:30:14.342375+02
6f5efb4a-6d0e-46b8-ba7c-07c565292632	CHECKLIST_CREATED	CHECKLIST_INSTANCE	ae288aec-a727-40cd-9a27-e80c1f73cfd4	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-15"}	2026-02-15 03:30:15.613391+02
3580c160-e6de-4dc7-9e88-c2d61455cecb	ITEM_IN_PROGRESS	CHECKLIST_ITEM	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "ae288aec-a727-40cd-9a27-e80c1f73cfd4"}	2026-02-15 03:37:48.880528+02
27051271-131d-4cfa-a253-80ae5a5294d5	CHECKLIST_INSTANCE_DELETED	CHECKLIST_INSTANCE	4482e0f0-848c-4b65-9a19-ab3f8002770a	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-15 04:05:29.80211+02
3de39822-c94b-43e4-b5b0-4e9f68dc38b7	TEMPLATE_CREATED	CHECKLIST_TEMPLATE	21cf99ee-bdfd-43a9-bbdc-dde669aab884	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "item_count": 1, "template_name": "AFTERNOON-SHIFT"}	2026-02-15 18:40:20.67233+02
91537815-a5c1-4414-b42c-1fa6fbdd4299	ITEM_COMPLETED	CHECKLIST_ITEM	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	{"timestamp": "2026-02-15T17:12:59.594865+00:00", "item_title": "Confirm RTGS status", "instance_id": "ae288aec-a727-40cd-9a27-e80c1f73cfd4", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-15 19:12:59.90101+02
e668291b-b04a-45ca-b3ef-45bd666cedbf	ITEM_COMPLETED	CHECKLIST_ITEM	11c46726-a8d8-4a52-a5d6-6fa6c2dc7676	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "ae288aec-a727-40cd-9a27-e80c1f73cfd4"}	2026-02-15 19:13:01.072254+02
54b0d356-92d1-4d44-8500-241f200bac3a	ITEM_IN_PROGRESS	CHECKLIST_ITEM	139946c5-bfa1-41aa-b386-0e7fc7f06ba4	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "ae288aec-a727-40cd-9a27-e80c1f73cfd4"}	2026-02-15 19:13:27.001914+02
69363be1-ebbc-495d-a006-95c7d9c974bb	ITEM_COMPLETED	CHECKLIST_ITEM	139946c5-bfa1-41aa-b386-0e7fc7f06ba4	{"timestamp": "2026-02-15T17:13:43.232306+00:00", "item_title": "Attend to handover", "instance_id": "ae288aec-a727-40cd-9a27-e80c1f73cfd4", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-15 19:13:43.550688+02
ad7f0cd3-52d0-4732-b735-d06ff7aee17e	ITEM_COMPLETED	CHECKLIST_ITEM	139946c5-bfa1-41aa-b386-0e7fc7f06ba4	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "ae288aec-a727-40cd-9a27-e80c1f73cfd4"}	2026-02-15 19:13:44.752243+02
74adfbe7-3f1a-42cc-aee1-83a1dcf9c5d5	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	ae288aec-a727-40cd-9a27-e80c1f73cfd4	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-15T17:13:50.858724+00:00", "checklist_date": "2026-02-15"}	2026-02-15 19:13:51.175223+02
39f1423e-e5a4-4252-902a-52bb47d4a924	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	ae288aec-a727-40cd-9a27-e80c1f73cfd4	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-15 19:13:52.48837+02
33e40ff0-873e-4c38-93de-7bfc236336bb	CHECKLIST_CREATED	CHECKLIST_INSTANCE	6333123f-5e6a-4d40-aef7-58cd30f9d1e1	{"shift": "AFTERNOON", "timestamp": "2026-02-15T17:26:46.592371+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-15", "created_by_username": "ashumba"}	2026-02-15 19:26:46.875617+02
bde69dc2-59e3-464c-9a6d-2a9584dfcaf0	CHECKLIST_CREATED	CHECKLIST_INSTANCE	6333123f-5e6a-4d40-aef7-58cd30f9d1e1	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-15"}	2026-02-15 19:26:48.133997+02
e35dc01d-910f-4e49-a422-1550e8c78839	ITEM_IN_PROGRESS	CHECKLIST_ITEM	16dd4e74-1cca-4c14-b596-a05d8f0f74f0	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "6333123f-5e6a-4d40-aef7-58cd30f9d1e1"}	2026-02-15 19:27:04.505416+02
efc933f5-0088-4a05-861f-6852903e128d	CHECKLIST_CREATED	CHECKLIST_INSTANCE	8995ad68-36a2-428b-b89f-0828773a99a5	{"shift": "MORNING", "timestamp": "2026-02-16T11:55:55.802510+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-16", "created_by_username": "ashumba"}	2026-02-16 13:55:56.11343+02
961ec3af-7c44-4211-a72d-bcd022319130	CHECKLIST_CREATED	CHECKLIST_INSTANCE	8995ad68-36a2-428b-b89f-0828773a99a5	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-16"}	2026-02-16 13:55:57.536478+02
f2dddab5-2254-4b72-ae8f-e596b63c6361	CHECKLIST_CREATED	CHECKLIST_INSTANCE	fb7083a9-5d69-42c8-9b64-6c7f45f3a293	{"shift": "AFTERNOON", "timestamp": "2026-02-16T11:56:38.364242+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-16", "created_by_username": "ashumba"}	2026-02-16 13:56:38.632752+02
8c09c4e1-4cb7-495f-8ce1-323a5e9ca735	CHECKLIST_CREATED	CHECKLIST_INSTANCE	fb7083a9-5d69-42c8-9b64-6c7f45f3a293	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-16"}	2026-02-16 13:56:39.755178+02
cb713da8-dada-4868-be2f-04f2397f929c	ITEM_IN_PROGRESS	CHECKLIST_ITEM	d7771ee5-18d2-4e21-812e-0436e88a6f2f	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fb7083a9-5d69-42c8-9b64-6c7f45f3a293"}	2026-02-16 13:56:56.833717+02
e150aea7-db68-44b8-842e-3b468823877d	ITEM_IN_PROGRESS	CHECKLIST_ITEM	ef9074a2-8ebf-451f-b462-d59445a21a63	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "8995ad68-36a2-428b-b89f-0828773a99a5"}	2026-02-16 20:28:06.612298+02
d511ac4a-11e6-4cc9-bc1c-6cd011f7e65d	ITEM_IN_PROGRESS	CHECKLIST_ITEM	00105457-f839-4b27-810b-3cbdd48d350f	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "8995ad68-36a2-428b-b89f-0828773a99a5"}	2026-02-17 08:41:31.505894+02
cbc09189-af59-403b-bff0-2e34a63cbe99	ITEM_COMPLETED	CHECKLIST_ITEM	00105457-f839-4b27-810b-3cbdd48d350f	{"timestamp": "2026-02-17T06:42:01.297981+00:00", "item_title": "Attend to handover", "instance_id": "8995ad68-36a2-428b-b89f-0828773a99a5", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-17 08:42:01.491983+02
ef64d877-3a22-4104-b7e1-140298145bfa	ITEM_COMPLETED	CHECKLIST_ITEM	00105457-f839-4b27-810b-3cbdd48d350f	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "8995ad68-36a2-428b-b89f-0828773a99a5"}	2026-02-17 08:42:02.258206+02
50c84532-627a-4cd0-b1ac-cd8c848debee	CHECKLIST_CREATED	CHECKLIST_INSTANCE	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	{"shift": "MORNING", "timestamp": "2026-02-17T11:20:27.464654+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-17", "created_by_username": "ashumba"}	2026-02-17 13:20:27.640605+02
f84f413b-a442-4c81-9789-020cec9405ea	CHECKLIST_CREATED	CHECKLIST_INSTANCE	1322c5e9-0fd5-4c42-82ed-700a7aeeca36	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-17"}	2026-02-17 13:20:28.466571+02
cf0e45a6-9695-4ae4-8750-6f962a3fef78	CHECKLIST_CREATED	CHECKLIST_INSTANCE	cab84a21-620f-4af3-af48-e0ca03aff17a	{"shift": "AFTERNOON", "timestamp": "2026-02-17T12:26:49.692959+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-17", "created_by_username": "ashumba"}	2026-02-17 14:26:49.987819+02
aa210c66-aa96-4498-b053-cfa76a6ecc23	CHECKLIST_CREATED	CHECKLIST_INSTANCE	cab84a21-620f-4af3-af48-e0ca03aff17a	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-17"}	2026-02-17 14:26:51.197757+02
32cbfb6d-7407-4164-8313-dd596b425e0b	ITEM_IN_PROGRESS	CHECKLIST_ITEM	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36"}	2026-02-17 14:31:19.321752+02
a523170e-7cc6-41d9-8560-6f74c5b21a9a	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	2cf929ca-5cf1-45f1-8a25-1985c5f107a6	{"reason": "Starting work on subitem", "status": "IN_PROGRESS", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-17 14:31:37.535949+02
d3cc0777-a5b6-4871-8f80-cbcc2f9f5437	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	4f2f6328-cf55-4989-8c7b-6646d6e173e2	{"reason": "Starting work on subitem", "status": "IN_PROGRESS", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-17 14:42:05.519615+02
12f6ca27-33a6-4239-806d-c458c1146b8b	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	2d55d414-046f-43d1-b8ab-0e4b8ec3e607	{"reason": "Starting work on subitem", "status": "IN_PROGRESS", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-17 19:11:34.437671+02
8c503a26-01fc-432b-85d1-ff62b2aca1bb	ITEM_IN_PROGRESS	CHECKLIST_ITEM	9944b4c0-0896-4340-9cbe-88bc1bbdc47f	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36"}	2026-02-18 09:17:33.846715+02
a4ff9a80-469d-4ea0-ba9e-4abcdbb24308	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	2cf929ca-5cf1-45f1-8a25-1985c5f107a6	{"reason": null, "status": "COMPLETED", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 10:20:09.52561+02
75d16853-9ee5-44c9-864f-1e0adeaafc1c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	4f2f6328-cf55-4989-8c7b-6646d6e173e2	{"reason": null, "status": "COMPLETED", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 12:07:13.302491+02
a94b69fe-a460-42e8-8a8a-c5bb268b4e0e	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	2d55d414-046f-43d1-b8ab-0e4b8ec3e607	{"reason": null, "status": "COMPLETED", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 12:07:30.090812+02
9ad8d902-e3b4-4675-b4cb-529595886973	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	bd35eafd-10ea-4ae0-845b-355707a97c2d	{"reason": "Starting work on subitem", "status": "IN_PROGRESS", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 12:07:40.301799+02
0e7ed791-78ea-4b22-ad62-4f0238ae5f6c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	bd35eafd-10ea-4ae0-845b-355707a97c2d	{"reason": null, "status": "COMPLETED", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 12:29:40.188178+02
027898f4-a3bd-4536-bcef-9eb290359696	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	44019edf-2a80-439d-8199-08ac84c37107	{"reason": null, "status": "IN_PROGRESS", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 12:30:13.975921+02
7c4b482b-65b3-454d-9a4d-4f32436939ad	SUBITEM_SKIPPED	CHECKLIST_SUBITEM	44019edf-2a80-439d-8199-08ac84c37107	{"reason": "This action requires assessment by the Treasury team. Problem  is only recognized and attended to when treasury points it out.", "status": "SKIPPED", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 13:10:15.919776+02
2f55d597-5270-4492-9f7d-f0634deb7e23	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	170b9115-e896-4960-8ff2-71379987ee38	{"reason": null, "status": "IN_PROGRESS", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": false}	2026-02-18 13:24:25.12914+02
83e67c83-8ff4-4a4f-9e3d-2ee5e260d7ad	SUBITEM_FAILED	CHECKLIST_SUBITEM	170b9115-e896-4960-8ff2-71379987ee38	{"reason": "System administrator denied access to Live Schema. Requesting access to Disaster Recovery Schema.", "status": "FAILED", "item_id": "be22d7bf-642e-49ac-8f57-44a9e14dcd7e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "all_subitems_done": true}	2026-02-18 13:31:50.756725+02
2717ad16-410a-41f7-ad93-1c25ab4b3d98	ITEM_COMPLETED	CHECKLIST_ITEM	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	{"timestamp": "2026-02-18T12:01:48.831157+00:00", "item_title": "Confirm RTGS status", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-18 14:01:49.009824+02
49c80730-4bfd-4dd0-ac6d-3206b7baeda6	ITEM_COMPLETED	CHECKLIST_ITEM	be22d7bf-642e-49ac-8f57-44a9e14dcd7e	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "1322c5e9-0fd5-4c42-82ed-700a7aeeca36"}	2026-02-18 14:01:49.738515+02
0b362115-3139-4bf6-aa8f-46432060348b	CHECKLIST_CREATED	CHECKLIST_INSTANCE	f6a9725f-5f42-4dce-84df-923eeaa73405	{"shift": "MORNING", "timestamp": "2026-02-18T12:30:36.971179+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-18", "created_by_username": "ashumba"}	2026-02-18 14:30:37.293978+02
91963ac0-4cf8-42e4-88c0-80d08e580a3f	CHECKLIST_CREATED	CHECKLIST_INSTANCE	f6a9725f-5f42-4dce-84df-923eeaa73405	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-18"}	2026-02-18 14:30:38.424054+02
85dac3d2-3689-4d92-8f70-a36e56c2977d	ITEM_IN_PROGRESS	CHECKLIST_ITEM	02126b33-3a76-43f9-96b7-59c05f5e66fa	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405"}	2026-02-18 14:31:25.267404+02
cbd20eb7-0e19-401d-ac70-c393230fd280	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	236745da-4c6f-4f98-a7c3-f427f01fd880	{"reason": null, "status": "IN_PROGRESS", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:31:37.503135+02
639c4cbe-9d32-471b-98b7-a8cf9d8f383f	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	236745da-4c6f-4f98-a7c3-f427f01fd880	{"reason": null, "status": "COMPLETED", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:31:54.623884+02
be00ab70-3389-4308-a0b1-e7a8b524ffe1	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	92569b27-7543-4a01-b7a6-4f2968ec5aea	{"reason": null, "status": "IN_PROGRESS", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:32:28.997879+02
072d7fe2-24d7-4cb8-bfdc-66c2e539064c	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	244ac4ba-1469-4f7e-97a4-3242686f3238	{"reason": null, "status": "IN_PROGRESS", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:32:39.271835+02
964612f3-b698-42e1-8898-8f9c40ddc921	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	1c478dfa-4ffe-4dc9-b732-0dc95eba4e67	{"reason": null, "status": "IN_PROGRESS", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:32:45.529253+02
b588db69-6942-4640-9bbf-d75c7c88824d	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	ac426a5a-180c-488b-a8ac-7d4cc2f13e7d	{"reason": null, "status": "IN_PROGRESS", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:32:50.128844+02
b110f7ab-7767-43e0-a68a-73ad86a30e82	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	dd3d28e4-9a22-437d-ab36-abb4b5e73c01	{"reason": null, "status": "IN_PROGRESS", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:32:54.07707+02
e492c82f-4de1-416a-a54e-417b784dc55c	CHECKLIST_CREATED	CHECKLIST_INSTANCE	770de27a-d38f-4658-8e30-a9d28193fa71	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-19"}	2026-02-19 22:38:46.199058+02
a8d49474-cc6a-4323-b13e-e8f40a83fbdc	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	92569b27-7543-4a01-b7a6-4f2968ec5aea	{"reason": null, "status": "COMPLETED", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:33:20.200287+02
94fd1e40-5336-4614-90d9-60951cfee793	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	1c478dfa-4ffe-4dc9-b732-0dc95eba4e67	{"reason": null, "status": "COMPLETED", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:33:41.176891+02
496ff587-87a8-465a-966b-f5b3f5ee8252	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	ac426a5a-180c-488b-a8ac-7d4cc2f13e7d	{"reason": null, "status": "COMPLETED", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:33:54.587022+02
2b45a6b2-4f01-4efa-937b-5ea535728afc	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	dd3d28e4-9a22-437d-ab36-abb4b5e73c01	{"reason": null, "status": "COMPLETED", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": false}	2026-02-18 14:33:59.588828+02
8f1643d6-314a-46b0-99ca-92a81091a359	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	244ac4ba-1469-4f7e-97a4-3242686f3238	{"reason": null, "status": "COMPLETED", "item_id": "02126b33-3a76-43f9-96b7-59c05f5e66fa", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "all_subitems_done": true}	2026-02-18 14:34:15.429713+02
c1cb0949-ad7f-45ee-8c01-1bfec46b3d57	ITEM_COMPLETED	CHECKLIST_ITEM	02126b33-3a76-43f9-96b7-59c05f5e66fa	{"timestamp": "2026-02-18T12:34:26.252872+00:00", "item_title": "Confirm RTGS status", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-18 14:34:26.465545+02
bf0c9c3a-6c47-4eb2-84dc-dd8a30f09bfd	ITEM_COMPLETED	CHECKLIST_ITEM	02126b33-3a76-43f9-96b7-59c05f5e66fa	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405"}	2026-02-18 14:34:27.283494+02
1d2ca84a-7280-4adc-959c-74d4ad08b93a	ITEM_IN_PROGRESS	CHECKLIST_ITEM	62134017-f13a-46b7-8025-ac81779b3ecf	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405"}	2026-02-18 14:35:11.269217+02
c9874e66-62ec-42d4-ae06-a6fd8f21f39b	ITEM_COMPLETED	CHECKLIST_ITEM	62134017-f13a-46b7-8025-ac81779b3ecf	{"timestamp": "2026-02-18T12:35:21.765326+00:00", "item_title": "Attend to handover", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-18 14:35:21.981943+02
df5331aa-1854-4432-8db0-7aae21b77ae8	ITEM_COMPLETED	CHECKLIST_ITEM	62134017-f13a-46b7-8025-ac81779b3ecf	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "f6a9725f-5f42-4dce-84df-923eeaa73405"}	2026-02-18 14:35:22.866284+02
71f15a59-ddfe-46b9-8ae1-963fba911695	CHECKLIST_CREATED	CHECKLIST_INSTANCE	129654b2-e0f1-404d-8193-0e9857637d3d	{"shift": "AFTERNOON", "timestamp": "2026-02-18T12:37:36.412059+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-18", "created_by_username": "ashumba"}	2026-02-18 14:37:36.72467+02
58c45e01-876f-41a7-bb9c-435a55f9e288	CHECKLIST_CREATED	CHECKLIST_INSTANCE	129654b2-e0f1-404d-8193-0e9857637d3d	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "21cf99ee-bdfd-43a9-bbdc-dde669aab884", "checklist_date": "2026-02-18"}	2026-02-18 14:37:37.574876+02
811367ec-2a52-49d0-a8a0-1fa9de88d5df	ITEM_IN_PROGRESS	CHECKLIST_ITEM	048346ea-8ed0-4ceb-bfd9-da95cde11254	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d"}	2026-02-18 14:46:37.376062+02
ba436d0a-e469-4f18-a564-5427d77d3ad9	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	7c8a84b7-4715-4c93-b8ce-6f5c5a4f9d93	{"reason": null, "status": "IN_PROGRESS", "item_id": "048346ea-8ed0-4ceb-bfd9-da95cde11254", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d", "all_subitems_done": false}	2026-02-18 14:47:54.534726+02
66c28445-0ee8-43e5-9179-168d84023191	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	3fa2c67e-b5b2-40b2-9fba-6f1572ed0935	{"reason": null, "status": "IN_PROGRESS", "item_id": "048346ea-8ed0-4ceb-bfd9-da95cde11254", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d", "all_subitems_done": false}	2026-02-18 16:01:44.379963+02
a33729d0-171f-474e-b7be-cd5f776bdb97	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	7c8a84b7-4715-4c93-b8ce-6f5c5a4f9d93	{"reason": null, "status": "COMPLETED", "item_id": "048346ea-8ed0-4ceb-bfd9-da95cde11254", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d", "all_subitems_done": false}	2026-02-18 16:02:00.194765+02
1cb8ec1b-b646-48d1-8045-131132995a06	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	3fa2c67e-b5b2-40b2-9fba-6f1572ed0935	{"reason": null, "status": "COMPLETED", "item_id": "048346ea-8ed0-4ceb-bfd9-da95cde11254", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d", "all_subitems_done": true}	2026-02-18 16:02:04.761445+02
0052a65a-8412-419b-bb0f-90a8e08dbb96	CHECKLIST_CREATED	CHECKLIST_INSTANCE	224606de-99ae-4fb6-8e48-f0368fe7208c	{"shift": "MORNING", "timestamp": "2026-02-19T07:19:43.460434+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-19", "created_by_username": "ashumba"}	2026-02-19 09:19:43.77575+02
fa268c4f-5de9-4a97-b6a8-1d3a3b86b21a	CHECKLIST_CREATED	CHECKLIST_INSTANCE	224606de-99ae-4fb6-8e48-f0368fe7208c	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-19"}	2026-02-19 09:19:45.056904+02
275f09d4-4617-42b0-9192-ac617723cb04	ITEM_IN_PROGRESS	CHECKLIST_ITEM	68fe6425-63a4-45d6-9769-f6c89a65ab3b	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c"}	2026-02-19 09:20:02.085779+02
b1fb237b-8621-4dc1-a76e-d074662e0932	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	099005dd-4b96-48ab-a801-366fa72e5025	{"reason": null, "status": "IN_PROGRESS", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 09:21:36.805426+02
7e4483cb-7fac-488d-b13a-4ea6ad4727e9	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	099005dd-4b96-48ab-a801-366fa72e5025	{"reason": null, "status": "COMPLETED", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 09:21:44.234659+02
0dccf7c2-d47d-44c7-87d2-6c9d965df395	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	4a5927a3-e8a3-49ab-a551-15fc9eafbd0b	{"reason": null, "status": "IN_PROGRESS", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 09:21:52.671303+02
b7a13d18-ea49-4f7d-953f-97860a8d502c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	4a5927a3-e8a3-49ab-a551-15fc9eafbd0b	{"reason": null, "status": "COMPLETED", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 09:21:59.3148+02
a5555f76-e0c6-47a7-a24b-177a257d4797	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	194836d4-4e6d-41a8-948b-35b621e3cb53	{"reason": null, "status": "IN_PROGRESS", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 09:22:09.227171+02
2f6cb172-1dfc-48f5-a996-7a14721191ab	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	194836d4-4e6d-41a8-948b-35b621e3cb53	{"reason": null, "status": "COMPLETED", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 09:22:16.500529+02
7e8cefc4-e13d-43a3-b96f-b0d0733a0464	ITEM_IN_PROGRESS	CHECKLIST_ITEM	420e3103-d3f9-4b6f-a07c-a834296e0693	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c"}	2026-02-19 11:33:48.762314+02
31063125-d66b-481a-8ee9-21d9eb9e2182	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	21cf99ee-bdfd-43a9-bbdc-dde669aab884	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON-SHIFT"}	2026-02-19 15:36:40.387125+02
fc633de9-b079-4a0d-81fb-af39ab391141	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	21cf99ee-bdfd-43a9-bbdc-dde669aab884	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON-SHIFT"}	2026-02-19 15:38:59.720445+02
5f3cbdd2-1baa-4c17-8a29-f3997b4ac7fc	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	21cf99ee-bdfd-43a9-bbdc-dde669aab884	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON-SHIFT"}	2026-02-19 15:39:07.263044+02
8261ea86-87b6-4b28-b622-350073ccb06f	TEMPLATE_CREATED	CHECKLIST_TEMPLATE	e67e5a68-e838-4729-b667-b39f0f9bd208	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "item_count": 3, "template_name": "AFTERNOON-SHIFT"}	2026-02-19 16:12:10.565051+02
70bd22ee-edcb-4839-853b-169f80e80256	CHECKLIST_CREATED	CHECKLIST_INSTANCE	c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105	{"shift": "AFTERNOON", "timestamp": "2026-02-19T14:14:32.849389+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-19", "created_by_username": "ashumba"}	2026-02-19 16:14:33.157873+02
4c1316ff-379d-4402-9441-608dd11e96da	CHECKLIST_CREATED	CHECKLIST_INSTANCE	c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-19"}	2026-02-19 16:14:34.491303+02
17cd7c05-49d9-4c4e-8f0a-dc9c48fc86d9	ITEM_IN_PROGRESS	CHECKLIST_ITEM	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105"}	2026-02-19 16:15:14.512654+02
a400a18e-8eaf-42ff-b607-15b9943a9eb7	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	7abbbbe5-4387-4af2-a76d-542956b41a44	{"reason": null, "status": "IN_PROGRESS", "item_id": "5c8640ee-a9cc-4b12-8b60-8e8fcde84b43", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:15:26.159404+02
2853c44a-8890-475a-ae8a-b939c0cb8520	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	7abbbbe5-4387-4af2-a76d-542956b41a44	{"reason": null, "status": "COMPLETED", "item_id": "5c8640ee-a9cc-4b12-8b60-8e8fcde84b43", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:15:33.389422+02
0924eed5-2115-4885-bcf6-5ad1296eed1e	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	6e93c754-f2e3-4572-b69e-8ab8a079d305	{"reason": null, "status": "IN_PROGRESS", "item_id": "5c8640ee-a9cc-4b12-8b60-8e8fcde84b43", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:15:40.25514+02
22846357-9251-4a35-b448-5c5ca6e9a23d	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	6e93c754-f2e3-4572-b69e-8ab8a079d305	{"reason": null, "status": "COMPLETED", "item_id": "5c8640ee-a9cc-4b12-8b60-8e8fcde84b43", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:15:44.936139+02
573be9a2-cd1d-40d7-af09-e7c6d183170f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	789a0a9b-33f9-4cdf-a5e3-bbf3236e8808	{"reason": null, "status": "IN_PROGRESS", "item_id": "5c8640ee-a9cc-4b12-8b60-8e8fcde84b43", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:15:52.279162+02
16328232-a56a-4162-9c0a-0fe316aaec02	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	789a0a9b-33f9-4cdf-a5e3-bbf3236e8808	{"reason": null, "status": "COMPLETED", "item_id": "5c8640ee-a9cc-4b12-8b60-8e8fcde84b43", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": true}	2026-02-19 16:15:57.018924+02
d794c558-1108-49ae-b244-c34a85713eef	ITEM_COMPLETED	CHECKLIST_ITEM	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	{"timestamp": "2026-02-19T14:16:26.064068+00:00", "item_title": "UAT01 Sandbox", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-19 16:16:26.421124+02
493aacee-78d8-4974-9a76-d5e18ff3170c	ITEM_COMPLETED	CHECKLIST_ITEM	5c8640ee-a9cc-4b12-8b60-8e8fcde84b43	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105"}	2026-02-19 16:16:27.729691+02
e2d1855d-df5a-4935-a999-1ae2b959b6f3	ITEM_IN_PROGRESS	CHECKLIST_ITEM	d963f2b8-26e0-4684-8d98-8e1ce8703d21	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105"}	2026-02-19 16:16:36.883564+02
898600be-b9ea-4d0c-babf-732e2677e2b5	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	17193cf5-6f32-4294-9335-0bc4f0521432	{"reason": null, "status": "IN_PROGRESS", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:16:45.047362+02
e45052f0-b0db-46cd-bfaa-88502efec59e	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	17193cf5-6f32-4294-9335-0bc4f0521432	{"reason": null, "status": "COMPLETED", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:16:49.547506+02
44adc0c4-2e11-448f-a77e-07d4cdbb1220	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	fc83b722-0beb-4128-ad78-8e52cb0df57d	{"reason": null, "status": "IN_PROGRESS", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:16:56.684287+02
60a265b7-9ae2-4184-9f27-a68745fda64a	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	fc83b722-0beb-4128-ad78-8e52cb0df57d	{"reason": null, "status": "COMPLETED", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:01.311154+02
d353eba7-d6f6-471b-b973-0b5c1c7fb481	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	3198de4f-f7b1-4bd9-bea3-20c7366503d1	{"reason": null, "status": "IN_PROGRESS", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:08.749959+02
65b1a1eb-0c0b-4712-a456-a3e645089ad7	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	3198de4f-f7b1-4bd9-bea3-20c7366503d1	{"reason": null, "status": "COMPLETED", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:12.172431+02
241132c6-cf27-4d8f-abbf-b3067744b286	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	826a72d6-73c6-4e0c-bb09-0d3ac6e541cb	{"reason": null, "status": "IN_PROGRESS", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:19.677763+02
fa86da7f-af0e-4379-a0a4-20ebcbd81388	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	826a72d6-73c6-4e0c-bb09-0d3ac6e541cb	{"reason": null, "status": "COMPLETED", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:23.136994+02
02515607-3702-4022-bfba-f886101f46d7	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	e3613d23-9d47-429d-873f-dc60c7d4534f	{"reason": null, "status": "IN_PROGRESS", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:30.739444+02
c15e74a6-1e7f-4ae8-a0d7-0cf9b5cb25ae	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	e3613d23-9d47-429d-873f-dc60c7d4534f	{"reason": null, "status": "COMPLETED", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:35.464946+02
163dbcf4-fb0e-4db7-aef6-7453505764e0	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	c3ced5d8-2cdb-4dd2-ac13-fa8974533f35	{"reason": null, "status": "IN_PROGRESS", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": false}	2026-02-19 16:17:42.532838+02
cd0d9d75-2299-4534-adf3-038131e2dc0f	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	c3ced5d8-2cdb-4dd2-ac13-fa8974533f35	{"reason": null, "status": "COMPLETED", "item_id": "d963f2b8-26e0-4684-8d98-8e1ce8703d21", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "all_subitems_done": true}	2026-02-19 16:17:45.828988+02
257bee6e-37f9-40e7-82f1-72461801427f	ITEM_COMPLETED	CHECKLIST_ITEM	d963f2b8-26e0-4684-8d98-8e1ce8703d21	{"timestamp": "2026-02-19T14:17:57.508432+00:00", "item_title": "IDC EOD Processes", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-19 16:17:57.842964+02
c72f336f-361a-4636-99a4-9b4cf47b8245	ITEM_COMPLETED	CHECKLIST_ITEM	d963f2b8-26e0-4684-8d98-8e1ce8703d21	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105"}	2026-02-19 16:17:59.091448+02
6552b733-d9f7-4e77-aa42-28c5e8f8fbe7	ITEM_IN_PROGRESS	CHECKLIST_ITEM	633e27c8-5ca7-4234-95b8-7bcc2113b37f	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105"}	2026-02-19 16:18:09.139777+02
c4a7cb8e-c861-493f-876e-8a2997952a96	ITEM_COMPLETED	CHECKLIST_ITEM	633e27c8-5ca7-4234-95b8-7bcc2113b37f	{"timestamp": "2026-02-19T14:18:17.526433+00:00", "item_title": "Post EOD Reports", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-19 16:18:17.856344+02
b959a68a-d48a-463a-a31f-5b347fbeaa7b	ITEM_COMPLETED	CHECKLIST_ITEM	633e27c8-5ca7-4234-95b8-7bcc2113b37f	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "c3c4380b-9b3b-4fc7-bbc5-51eaf1c11105"}	2026-02-19 16:18:19.037443+02
d3eb27f8-fd26-449b-8c7c-8b4021df59f0	ITEM_IN_PROGRESS	CHECKLIST_ITEM	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a"}	2026-02-19 21:22:15.099545+02
6144f5c0-7681-43c7-8af7-cc92c1dbe490	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	35012a82-0f85-40a6-a32e-484ef638aa0a	{"reason": null, "status": "IN_PROGRESS", "item_id": "904dc0cf-7942-4e08-b5f1-b0f91a5c7296", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a", "all_subitems_done": false}	2026-02-19 21:22:25.564941+02
22168ef0-ca62-44b1-9f8f-233e495d62b7	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	35012a82-0f85-40a6-a32e-484ef638aa0a	{"reason": null, "status": "COMPLETED", "item_id": "904dc0cf-7942-4e08-b5f1-b0f91a5c7296", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a", "all_subitems_done": false}	2026-02-19 21:26:41.828651+02
9b7d88f3-f5fc-47ac-80b6-ef5332ee405b	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	2d73bcbc-a676-4284-acb1-c9a63961ae02	{"reason": null, "status": "IN_PROGRESS", "item_id": "904dc0cf-7942-4e08-b5f1-b0f91a5c7296", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a", "all_subitems_done": false}	2026-02-19 21:27:01.010675+02
61d9423c-0f10-48d5-aae0-01c673db3a1a	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	2d73bcbc-a676-4284-acb1-c9a63961ae02	{"reason": null, "status": "COMPLETED", "item_id": "904dc0cf-7942-4e08-b5f1-b0f91a5c7296", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a", "all_subitems_done": true}	2026-02-19 21:27:24.117736+02
47a98098-95b9-4013-bfcf-14e3f1abb7f9	ITEM_COMPLETED	CHECKLIST_ITEM	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	{"timestamp": "2026-02-19T19:50:42.113606+00:00", "item_title": "UAT Sandbox", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 21:50:42.397277+02
b15a3486-46e4-442b-8572-4fe38f813a69	ITEM_COMPLETED	CHECKLIST_ITEM	904dc0cf-7942-4e08-b5f1-b0f91a5c7296	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cab84a21-620f-4af3-af48-e0ca03aff17a"}	2026-02-19 21:50:43.655313+02
2dd0e230-9aaf-40a9-b4ab-544325c9e61c	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	cab84a21-620f-4af3-af48-e0ca03aff17a	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-19T20:20:03.845640+00:00", "checklist_date": "2026-02-17"}	2026-02-19 22:20:04.155245+02
cbcf9e78-cb81-4c23-9aa0-a031467ffa03	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	cab84a21-620f-4af3-af48-e0ca03aff17a	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-19 22:20:05.360301+02
23717634-9062-44c1-97df-5ad069d95724	ITEM_COMPLETED	CHECKLIST_ITEM	048346ea-8ed0-4ceb-bfd9-da95cde11254	{"timestamp": "2026-02-19T20:34:07.551723+00:00", "item_title": "UAT Sandbox", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 22:34:07.868377+02
ec060994-afeb-44bf-a5ce-f4e87dc1bbe5	ITEM_COMPLETED	CHECKLIST_ITEM	048346ea-8ed0-4ceb-bfd9-da95cde11254	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d"}	2026-02-19 22:34:09.018535+02
4fb7aa40-e16b-4068-9026-78c1db4cc26e	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	129654b2-e0f1-404d-8193-0e9857637d3d	{"status": "COMPLETED", "instance_id": "129654b2-e0f1-404d-8193-0e9857637d3d", "total_items": 1, "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 1, "completion_percentage": 100.0, "completed_with_exceptions": false}	2026-02-19 22:34:18.843674+02
fd6107b8-aede-4912-b52a-aa88decefe26	CHECKLIST_CREATED	CHECKLIST_INSTANCE	770de27a-d38f-4658-8e30-a9d28193fa71	{"shift": "MORNING", "timestamp": "2026-02-19T20:38:44.313779+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "949b7329-a40b-4281-bed9-7fe5e3ca89b9", "checklist_date": "2026-02-19", "created_by_username": "ashumba"}	2026-02-19 22:38:44.635855+02
9dfd6ef7-c936-491d-bd3a-68790b060afe	ITEM_IN_PROGRESS	CHECKLIST_ITEM	4060ea67-d475-4102-95cc-b44e26e90221	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 22:45:22.471322+02
5ace528b-46ac-4875-9605-25a9e34f35be	ITEM_COMPLETED	CHECKLIST_ITEM	4060ea67-d475-4102-95cc-b44e26e90221	{"timestamp": "2026-02-19T20:45:46.341704+00:00", "item_title": "Share Systems Uptime Status via email & WhatsApp @ 07:00", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 22:45:46.607529+02
a7769051-a921-4ec8-aea8-507ffb1b84e7	ITEM_COMPLETED	CHECKLIST_ITEM	4060ea67-d475-4102-95cc-b44e26e90221	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 22:45:47.845468+02
77947cad-163a-4c8b-bdc5-24e54e14c430	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	4fa47dca-c1e2-4c0e-ba1d-58e7d67c432a	{"reason": null, "status": "IN_PROGRESS", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 23:21:41.209975+02
5f192cc2-9c23-44af-8f29-546c127d43ee	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	4fa47dca-c1e2-4c0e-ba1d-58e7d67c432a	{"reason": null, "status": "COMPLETED", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 23:21:45.827682+02
6e881710-3944-4c2f-93fd-81b4aa23c07b	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	e3faac40-49a4-411b-be57-9b6b7a5d30bc	{"reason": null, "status": "IN_PROGRESS", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 23:21:59.689219+02
0beb7218-cb40-4d85-882a-dcc24ab05169	SUBITEM_SKIPPED	CHECKLIST_SUBITEM	e3faac40-49a4-411b-be57-9b6b7a5d30bc	{"reason": "Requires treasury inspection", "status": "SKIPPED", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 23:22:34.713779+02
ea83b169-6420-4eca-8499-a06cc325140b	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	3731a3ec-deca-4f0e-9e81-7a1d9e67b77c	{"reason": null, "status": "IN_PROGRESS", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": false}	2026-02-19 23:22:47.740058+02
1c9bd86e-0f0d-4edf-a84e-297c17c9b5f3	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	3731a3ec-deca-4f0e-9e81-7a1d9e67b77c	{"reason": null, "status": "COMPLETED", "item_id": "68fe6425-63a4-45d6-9769-f6c89a65ab3b", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "all_subitems_done": true}	2026-02-19 23:22:53.098978+02
33e50ebe-d6c4-4184-aeda-e9a4d2ed6efb	ITEM_COMPLETED	CHECKLIST_ITEM	68fe6425-63a4-45d6-9769-f6c89a65ab3b	{"timestamp": "2026-02-19T21:23:22.811197+00:00", "item_title": "Confirm RTGS status", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 23:23:23.095259+02
3e871ac1-d292-4e70-aaef-78aefd53ba77	ITEM_COMPLETED	CHECKLIST_ITEM	68fe6425-63a4-45d6-9769-f6c89a65ab3b	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c"}	2026-02-19 23:23:24.323668+02
0e07e6d9-2f3f-4180-aa7d-0cf4f0d272f8	ITEM_COMPLETED	CHECKLIST_ITEM	420e3103-d3f9-4b6f-a07c-a834296e0693	{"timestamp": "2026-02-19T21:23:54.035246+00:00", "item_title": "Attend to handover", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 23:23:54.338538+02
2cc45e6f-3f90-4069-98cb-e26ff2a992b5	ITEM_COMPLETED	CHECKLIST_ITEM	420e3103-d3f9-4b6f-a07c-a834296e0693	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c"}	2026-02-19 23:23:55.573933+02
7b3e1545-cd3b-4916-b462-ab7e1c0daf5b	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	224606de-99ae-4fb6-8e48-f0368fe7208c	{"status": "COMPLETED", "instance_id": "224606de-99ae-4fb6-8e48-f0368fe7208c", "total_items": 2, "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 2, "completion_percentage": 100.0, "completed_with_exceptions": true}	2026-02-19 23:24:22.214521+02
d7d46d72-ebcc-4dbe-9590-d866bb7bc4c0	ITEM_IN_PROGRESS	CHECKLIST_ITEM	a47e0016-976c-461c-9dac-67ba2d08ac24	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 23:50:18.016895+02
9ced68c8-c2f6-47b5-9f71-371bea23bf39	ITEM_COMPLETED	CHECKLIST_ITEM	a47e0016-976c-461c-9dac-67ba2d08ac24	{"timestamp": "2026-02-19T21:50:25.355251+00:00", "item_title": "Check all IDC services are functioning (OF Services)", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 23:50:25.661342+02
9d96b6d8-fa41-4d63-b2e3-803837920838	ITEM_COMPLETED	CHECKLIST_ITEM	a47e0016-976c-461c-9dac-67ba2d08ac24	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 23:50:26.960553+02
ffa210bc-2945-482a-a3a4-a207a0166eac	ITEM_IN_PROGRESS	CHECKLIST_ITEM	bf9c0f1f-d438-4391-b650-f3755f0a1941	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 23:50:35.02008+02
543fe3a6-c6dc-4220-8858-020d5be05031	ITEM_COMPLETED	CHECKLIST_ITEM	bf9c0f1f-d438-4391-b650-f3755f0a1941	{"timestamp": "2026-02-19T21:50:42.299365+00:00", "item_title": "Attend to handover notes from previous shift", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-19 23:50:42.590108+02
69e48d00-08b3-44e1-b5f0-53fa0c3b2412	ITEM_COMPLETED	CHECKLIST_ITEM	bf9c0f1f-d438-4391-b650-f3755f0a1941	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 23:50:43.824216+02
3131e7f3-d390-49c4-a59d-b9ea2c662bcd	ITEM_IN_PROGRESS	CHECKLIST_ITEM	d2515dfd-e9d8-49f9-8d84-e9e3cb5d0cc8	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "770de27a-d38f-4658-8e30-a9d28193fa71"}	2026-02-19 23:50:53.444077+02
ff9f6254-5248-4fab-b24b-3da374688aea	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	949b7329-a40b-4281-bed9-7fe5e3ca89b9	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "ICT Operations Day Shift (Morning)"}	2026-02-19 23:54:10.086119+02
1f093a00-e4ef-4cf8-ab29-3a49d2065532	CHECKLIST_CREATED	CHECKLIST_INSTANCE	76b62f94-7025-4116-b42c-52704cefff0e	{"shift": "MORNING", "timestamp": "2026-02-20T10:26:45.617817+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-20", "created_by_username": "ashumba"}	2026-02-20 12:26:45.872933+02
ecee37e0-f450-44ac-84b9-cc9b469dfd38	CHECKLIST_CREATED	CHECKLIST_INSTANCE	76b62f94-7025-4116-b42c-52704cefff0e	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-20"}	2026-02-20 12:26:46.870835+02
1692cb6b-07ab-4eb5-abde-cff0c3503cf4	ITEM_IN_PROGRESS	CHECKLIST_ITEM	a37fbaa0-4347-417e-8873-957686e23ce3	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e"}	2026-02-20 12:26:55.708626+02
dbf8d5c9-e21d-4918-889a-06cddf4c4362	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	428a42d5-8aec-4f61-b919-7ef6d7d16175	{"reason": null, "status": "IN_PROGRESS", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 12:28:52.947261+02
f2e11efe-d9d4-4590-bb0a-60a256264ed2	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	428a42d5-8aec-4f61-b919-7ef6d7d16175	{"reason": null, "status": "COMPLETED", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 12:29:02.19871+02
fc3ee9c0-4e93-4179-9977-5a5cf04caedd	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	5481509a-3b79-4e87-8466-af99c78bef18	{"reason": null, "status": "IN_PROGRESS", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:55:06.101644+02
91b7bd80-9080-4e6a-8fd5-5daba9cfc201	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	5481509a-3b79-4e87-8466-af99c78bef18	{"reason": null, "status": "COMPLETED", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:55:17.863419+02
a78c77df-344c-4e8c-881f-3b8ca3720c7f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	5afc3d8d-52da-4610-a163-6cf5c9a37ed1	{"reason": null, "status": "IN_PROGRESS", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:56:43.309466+02
cf66d97f-e6ef-4bca-9e77-cf59aef24848	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	5afc3d8d-52da-4610-a163-6cf5c9a37ed1	{"reason": null, "status": "COMPLETED", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:56:47.871253+02
76f343be-34f8-4ca8-93ea-5eadd067b4b2	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	730ce50e-619a-4a1c-aae5-3d9b0f7f5503	{"reason": null, "status": "IN_PROGRESS", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:56:54.250052+02
8a84817f-616f-4106-8ca9-c1d1d207f97c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	730ce50e-619a-4a1c-aae5-3d9b0f7f5503	{"reason": null, "status": "COMPLETED", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:56:58.853046+02
5402717f-80e2-48e8-93c2-0d51519ab062	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	60c80df7-12c4-4d51-af2a-dff929c0c3d5	{"reason": null, "status": "IN_PROGRESS", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:57:13.518105+02
ee43794f-d971-499c-98fe-310d5b241686	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	60c80df7-12c4-4d51-af2a-dff929c0c3d5	{"reason": null, "status": "COMPLETED", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:57:18.247802+02
84f4aefc-8524-4d89-aa54-69f6ff8296a8	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	e9dcc44d-81e4-4256-b857-3b3afdf75a75	{"reason": null, "status": "IN_PROGRESS", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": false}	2026-02-20 14:57:25.242204+02
77117434-ace8-4de8-9566-4df4183e38d8	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	e9dcc44d-81e4-4256-b857-3b3afdf75a75	{"reason": null, "status": "COMPLETED", "item_id": "a37fbaa0-4347-417e-8873-957686e23ce3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "all_subitems_done": true}	2026-02-20 14:57:30.091772+02
e4d84ed1-7ae8-4333-9df2-3a4b6224659d	ITEM_COMPLETED	CHECKLIST_ITEM	a37fbaa0-4347-417e-8873-957686e23ce3	{"timestamp": "2026-02-20T12:57:39.838828+00:00", "item_title": "Confirm RTGS status", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-20 14:57:40.157219+02
9b54231f-c93e-47b0-ba34-3ce757050b6d	ITEM_COMPLETED	CHECKLIST_ITEM	a37fbaa0-4347-417e-8873-957686e23ce3	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e"}	2026-02-20 14:57:41.408359+02
83b4befb-558d-49f7-b85e-23d840d003fc	ITEM_IN_PROGRESS	CHECKLIST_ITEM	eec31f4a-7f57-4131-8026-05c1b2c8e368	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e"}	2026-02-20 14:57:51.955591+02
046df038-fd29-44e0-8dbb-cdcfeeb589a9	ITEM_COMPLETED	CHECKLIST_ITEM	eec31f4a-7f57-4131-8026-05c1b2c8e368	{"timestamp": "2026-02-20T12:58:01.399010+00:00", "item_title": "Attend to handover", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-20 14:58:01.698315+02
85f9e834-ef40-42c4-8115-4cacb539c8aa	ITEM_COMPLETED	CHECKLIST_ITEM	eec31f4a-7f57-4131-8026-05c1b2c8e368	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e"}	2026-02-20 14:58:02.902779+02
fc0b65c8-6ac1-4dea-9734-94b424e1d401	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	76b62f94-7025-4116-b42c-52704cefff0e	{"status": "COMPLETED", "instance_id": "76b62f94-7025-4116-b42c-52704cefff0e", "total_items": 2, "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 2, "completion_percentage": 100.0, "completed_with_exceptions": false}	2026-02-20 14:58:17.894088+02
5b330902-4477-4fba-b9dd-efe8725fc6f7	CHECKLIST_CREATED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"shift": "AFTERNOON", "timestamp": "2026-02-20T12:59:18.819173+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-20", "created_by_username": "ashumba"}	2026-02-20 14:59:19.107221+02
0cedce8f-313f-47c2-9320-179d915e7463	CHECKLIST_CREATED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-20"}	2026-02-20 14:59:20.358857+02
0ae3756b-66f6-490e-a0c1-54009d2e22b0	ITEM_IN_PROGRESS	CHECKLIST_ITEM	0ce8602c-a6f8-4805-aec8-27a715bd5153	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0"}	2026-02-20 14:59:32.808027+02
95d70975-24d3-4496-b245-a0be80b79acb	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	b8e44af0-15e5-409d-80ad-14db8340b5ae	{"reason": null, "status": "IN_PROGRESS", "item_id": "0ce8602c-a6f8-4805-aec8-27a715bd5153", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 14:59:40.638392+02
ff4bc023-ca36-43b8-85d4-a21e54f3eceb	SUBITEM_FAILED	CHECKLIST_SUBITEM	b8e44af0-15e5-409d-80ad-14db8340b5ae	{"reason": "Wqweqrwawet", "status": "FAILED", "item_id": "0ce8602c-a6f8-4805-aec8-27a715bd5153", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 14:59:57.087794+02
2f71c900-fb5d-4cf5-94a8-3b34c3381851	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	589abb42-b7b5-4f76-b1b6-c34e7a1bef08	{"reason": null, "status": "IN_PROGRESS", "item_id": "0ce8602c-a6f8-4805-aec8-27a715bd5153", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 15:00:23.67036+02
8b9719e1-a329-4079-b607-e7a53b1106db	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-20 18:28:11.53619+02
e8c53380-f87b-4553-a16c-71f24c4ec795	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	589abb42-b7b5-4f76-b1b6-c34e7a1bef08	{"reason": null, "status": "COMPLETED", "item_id": "0ce8602c-a6f8-4805-aec8-27a715bd5153", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 15:00:29.058079+02
5462a79c-c746-41ac-a508-0b07badb530f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	ca2b82e1-fd54-4623-8884-fc3032944081	{"reason": null, "status": "IN_PROGRESS", "item_id": "0ce8602c-a6f8-4805-aec8-27a715bd5153", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 15:00:36.037703+02
eb0861f8-e8dc-446b-8519-0f71d32475c7	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	ca2b82e1-fd54-4623-8884-fc3032944081	{"reason": null, "status": "COMPLETED", "item_id": "0ce8602c-a6f8-4805-aec8-27a715bd5153", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": true}	2026-02-20 15:00:40.584206+02
507503a3-2362-4965-89a6-ce97e54dfaa9	ITEM_IN_PROGRESS	CHECKLIST_ITEM	359797d8-91b1-49da-aca3-37739ae99cad	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0"}	2026-02-20 15:00:50.000673+02
989534fd-2fa6-4013-b09d-424455ece31a	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	7a1a31eb-7275-4731-b536-af2d0d8dacc4	{"reason": null, "status": "IN_PROGRESS", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 15:00:57.231677+02
9dc2dd75-c896-45ba-9b72-cf5e7c20ddd6	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	7a1a31eb-7275-4731-b536-af2d0d8dacc4	{"reason": null, "status": "COMPLETED", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 15:01:01.898814+02
f46cf24c-cb80-402e-b756-9cff2a4c7ea5	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	beba9427-0911-4590-8ce2-b12400e067b2	{"reason": null, "status": "IN_PROGRESS", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:03:41.987599+02
9ea7633c-0907-4ff0-b518-a7f3190b0602	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	beba9427-0911-4590-8ce2-b12400e067b2	{"reason": null, "status": "COMPLETED", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:05:39.330435+02
e9f5db4e-5744-40c5-ab08-a392cb49e13c	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	ca33bf54-e813-4049-a911-3853164a2614	{"reason": null, "status": "IN_PROGRESS", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:05:54.191245+02
ae380f25-c86b-4b27-94e7-4d5436eba54d	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	ca33bf54-e813-4049-a911-3853164a2614	{"reason": null, "status": "COMPLETED", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:06:03.374769+02
6336b5a3-783f-4431-871d-ef23b83920c4	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	2e93f00d-effb-4703-907c-b964dddfc23d	{"reason": null, "status": "IN_PROGRESS", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:06:19.055385+02
c6e62e32-3f94-45ee-9433-54eaa19e462e	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	2e93f00d-effb-4703-907c-b964dddfc23d	{"reason": null, "status": "COMPLETED", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:06:29.695394+02
48390773-807a-4445-8759-bc514f4c849c	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	05bbfd5f-a31c-42bd-939e-0b49b459b8db	{"reason": null, "status": "IN_PROGRESS", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:07:07.124994+02
11057553-8982-40a3-ab68-158839b3a102	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	05bbfd5f-a31c-42bd-939e-0b49b459b8db	{"reason": null, "status": "COMPLETED", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:07:13.305849+02
4f8e6167-1fa6-414a-8ecb-e1fdbd8576bf	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	c2b1f50d-198a-4b8a-8bca-5655aa2a6eb0	{"reason": null, "status": "IN_PROGRESS", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": false}	2026-02-20 18:25:16.634442+02
7fb34ee6-e9ba-49d5-8349-0bd13334c365	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	c2b1f50d-198a-4b8a-8bca-5655aa2a6eb0	{"reason": null, "status": "COMPLETED", "item_id": "359797d8-91b1-49da-aca3-37739ae99cad", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "all_subitems_done": true}	2026-02-20 18:25:20.187705+02
436880c9-5bef-4ab1-9213-511334be3152	ITEM_IN_PROGRESS	CHECKLIST_ITEM	06ea8fe9-53ce-4cef-baf4-1831dab46f39	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0"}	2026-02-20 18:25:45.367179+02
6b18724d-4247-42d0-9106-3a0a5e93daf1	ITEM_COMPLETED	CHECKLIST_ITEM	06ea8fe9-53ce-4cef-baf4-1831dab46f39	{"timestamp": "2026-02-20T16:26:42.293763+00:00", "item_title": "Post EOD Reports", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-20 18:26:42.57455+02
1b714aaa-3929-4c72-97fe-5be6b2f6e4c2	ITEM_COMPLETED	CHECKLIST_ITEM	06ea8fe9-53ce-4cef-baf4-1831dab46f39	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0"}	2026-02-20 18:26:43.840359+02
e311dab0-096c-4d1d-9805-fad0415b1c0f	ITEM_COMPLETED	CHECKLIST_ITEM	0ce8602c-a6f8-4805-aec8-27a715bd5153	{"timestamp": "2026-02-20T16:27:01.474700+00:00", "item_title": "UAT01 Sandbox", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-20 18:27:01.805742+02
9fcea8e0-3398-48b6-8a3c-47b9b49272aa	ITEM_COMPLETED	CHECKLIST_ITEM	0ce8602c-a6f8-4805-aec8-27a715bd5153	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0"}	2026-02-20 18:27:03.051273+02
87b61472-81d8-4509-be82-34a2d6d16c59	ITEM_COMPLETED	CHECKLIST_ITEM	359797d8-91b1-49da-aca3-37739ae99cad	{"timestamp": "2026-02-20T16:27:48.882831+00:00", "item_title": "IDC EOD Processes", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-20 18:27:49.194893+02
a40c8e1f-38fc-4d5a-8769-94d623e1f48f	ITEM_COMPLETED	CHECKLIST_ITEM	359797d8-91b1-49da-aca3-37739ae99cad	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0"}	2026-02-20 18:27:50.520934+02
363e2e4b-a44e-469d-ae45-8fda6fe27843	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-20T16:28:10.019998+00:00", "checklist_date": "2026-02-20"}	2026-02-20 18:28:10.33415+02
f47b9278-07f7-4778-b942-d0eb80624c43	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"shift": "AFTERNOON", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "timestamp": "2026-02-20T16:29:44.424476+00:00", "checklist_date": "2026-02-20"}	2026-02-20 18:29:44.740333+02
8fe9ec40-54dd-40fa-8600-67655cad9c23	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga"}	2026-02-20 18:29:46.030896+02
43a21af1-4a52-4486-803b-41b43aad705c	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	cdab3d3c-afc5-4fca-8dc2-27da43af59b0	{"status": "COMPLETED", "instance_id": "cdab3d3c-afc5-4fca-8dc2-27da43af59b0", "total_items": 3, "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 3, "completion_percentage": 100.0, "completed_with_exceptions": true}	2026-02-20 18:49:57.669768+02
e3535eaa-54ba-4abd-8543-68e08f8b5c9c	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "MORNING-SHIFT"}	2026-02-20 19:54:47.326707+02
3cfc8103-b58a-47bb-a56a-e75131179a1b	CHECKLIST_CREATED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"shift": "MORNING", "timestamp": "2026-02-21T11:28:12.471380+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-21", "created_by_username": "ashumba"}	2026-02-21 13:28:12.799593+02
a8002aa5-5b81-4642-ae97-9bc0f98d6abc	CHECKLIST_CREATED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-21"}	2026-02-21 13:28:14.209715+02
5c1c6601-c122-483c-8d55-e0d94efc5601	ITEM_IN_PROGRESS	CHECKLIST_ITEM	ece87da3-06a9-4b2b-a087-c4e3a362aa85	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a"}	2026-02-21 13:28:42.869025+02
f95e3410-ec91-4c60-8dc6-4fd294e8788f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	b8e93f04-ba45-461d-8ffe-a06468f549ce	{"reason": null, "status": "IN_PROGRESS", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:28:51.806968+02
94f877ec-f5a5-45fe-8ec8-ec9d25470c78	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	b8e93f04-ba45-461d-8ffe-a06468f549ce	{"reason": null, "status": "COMPLETED", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:28:56.795521+02
38e51577-e26d-461f-aadc-603ac002e31f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	7a2d33b5-c1b3-4861-b8f4-7c5041b8dafd	{"reason": null, "status": "IN_PROGRESS", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:29:04.010782+02
8a714910-6d99-4a78-9c91-ee58ab17fcf2	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	7a2d33b5-c1b3-4861-b8f4-7c5041b8dafd	{"reason": null, "status": "COMPLETED", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:29:09.004622+02
6fededcf-aeb0-4527-b50c-07b096fbcad0	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	cc8bcaf0-e54c-4867-9255-446867cf54d4	{"reason": null, "status": "IN_PROGRESS", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:29:16.24133+02
a2d308d6-6a9a-41b1-be54-9ae8dd635c8c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	cc8bcaf0-e54c-4867-9255-446867cf54d4	{"reason": null, "status": "COMPLETED", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:29:19.906566+02
903b2d3d-c03b-4394-8d45-be5f6baa3b8a	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	2b39cdbe-9c06-43bf-82bd-42861135e5a7	{"reason": null, "status": "IN_PROGRESS", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:30:34.754643+02
fae6da99-d71b-4db4-ad78-a979bdbb7773	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	2b39cdbe-9c06-43bf-82bd-42861135e5a7	{"reason": null, "status": "COMPLETED", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:30:39.918545+02
72963434-fb8a-44c4-8ba8-484a6747d02f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	f6556d5d-7b94-47d4-bb6c-c49c9eaae75b	{"reason": null, "status": "IN_PROGRESS", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:30:54.411738+02
52fdf531-c257-4b85-b5c7-a193f7abdee4	SUBITEM_SKIPPED	CHECKLIST_SUBITEM	f6556d5d-7b94-47d4-bb6c-c49c9eaae75b	{"reason": "Treasury to look into it... we did not have access the system to see payment settlement. as such, we await treasury confirmation on payment settlement", "status": "SKIPPED", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:32:38.884859+02
eb94e737-e1dd-4936-96a3-20c108df38d2	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	9d6f7ec4-90be-4b4b-ac51-4c8068310df9	{"reason": null, "status": "IN_PROGRESS", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": false}	2026-02-21 13:34:14.084116+02
ae7410c4-d901-45ca-adf3-b962fd7d7121	SUBITEM_FAILED	CHECKLIST_SUBITEM	9d6f7ec4-90be-4b4b-ac51-4c8068310df9	{"reason": "We do not have access to live db. DBAs to assist", "status": "FAILED", "item_id": "ece87da3-06a9-4b2b-a087-c4e3a362aa85", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "all_subitems_done": true}	2026-02-21 13:34:47.649545+02
56b0344d-7304-4039-a235-467d2f4440ea	ITEM_IN_PROGRESS	CHECKLIST_ITEM	225835b3-c25b-408c-bb1c-87acbe76c668	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a"}	2026-02-21 13:35:14.67458+02
ae3cd283-5cd2-45b4-896f-0e5cca75382a	ITEM_COMPLETED	CHECKLIST_ITEM	225835b3-c25b-408c-bb1c-87acbe76c668	{"timestamp": "2026-02-21T11:35:21.702381+00:00", "item_title": "Attend to handover", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-21 13:35:22.054636+02
49e64ec1-397f-4ca1-9b59-644bbd507f0d	ITEM_COMPLETED	CHECKLIST_ITEM	225835b3-c25b-408c-bb1c-87acbe76c668	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a"}	2026-02-21 13:35:23.417108+02
cb502e94-0baf-4a48-a59e-6935b9ac7a0b	ITEM_COMPLETED	CHECKLIST_ITEM	ece87da3-06a9-4b2b-a087-c4e3a362aa85	{"timestamp": "2026-02-21T11:35:32.606083+00:00", "item_title": "Confirm RTGS status", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-21 13:35:32.967568+02
966d94b1-08db-4214-9ff3-74919178d17d	ITEM_COMPLETED	CHECKLIST_ITEM	ece87da3-06a9-4b2b-a087-c4e3a362aa85	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a"}	2026-02-21 13:35:34.428002+02
561f1d89-aaa7-4e72-9ef1-0818ee34eacd	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"shift": "MORNING", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "timestamp": "2026-02-21T11:36:08.770891+00:00", "checklist_date": "2026-02-21"}	2026-02-21 13:36:09.145214+02
fd0dc3cc-a6f8-4bca-b89d-623237bf8f92	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga"}	2026-02-21 13:36:12.190774+02
94dacd6e-635e-48d9-8ae0-9696e7287c14	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-21T11:36:30.010458+00:00", "checklist_date": "2026-02-21"}	2026-02-21 13:36:30.40861+02
1089c544-71c9-49c9-a64d-55d5ec389ba1	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-21 13:36:33.88416+02
5c1d9c81-e58d-467f-9af1-c3b03bd66c37	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	fa5f2978-b941-41c5-8380-5d57ee92be3a	{"status": "COMPLETED", "instance_id": "fa5f2978-b941-41c5-8380-5d57ee92be3a", "total_items": 2, "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 2, "completion_percentage": 100.0, "completed_with_exceptions": true}	2026-02-21 13:37:50.25334+02
02cdbfa5-515c-492a-9ef0-9b7a6faa1a8f	CHECKLIST_CREATED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"shift": "AFTERNOON", "timestamp": "2026-02-21T14:04:16.504520+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-21", "created_by_username": "ashumba"}	2026-02-21 16:04:16.844345+02
644740ba-50b2-4435-9f5a-ddbeec5aeeca	CHECKLIST_CREATED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-21"}	2026-02-21 16:04:18.16296+02
8e22290f-2364-415b-8ced-1c6b2c491114	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"shift": "AFTERNOON", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "timestamp": "2026-02-21T14:04:52.531795+00:00", "checklist_date": "2026-02-21"}	2026-02-21 16:04:52.902227+02
52cd33a6-c4e9-43cb-b9ff-6b95f21815fc	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga"}	2026-02-21 16:04:55.713179+02
bfa26461-d633-44f8-9515-958411654450	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-21T14:05:29.873610+00:00", "checklist_date": "2026-02-21"}	2026-02-21 16:05:30.245416+02
2cac5419-a131-46d8-bb37-4435e33d45c2	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-21 16:05:33.54162+02
f1d55198-6505-4188-8a90-a8d2e46f4d6c	ITEM_IN_PROGRESS	CHECKLIST_ITEM	83c587a9-11c7-4784-acd1-b8581c95588e	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d"}	2026-02-21 16:21:38.711701+02
641dbdb0-7b24-43d9-8f57-8d596f805ca0	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	6fa3ee40-0ffb-4d2f-b08a-3d2f80efdea8	{"reason": null, "status": "IN_PROGRESS", "item_id": "83c587a9-11c7-4784-acd1-b8581c95588e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-21 16:22:09.77293+02
22193d06-644c-4cb3-bc1e-b9980b40b3e0	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	6fa3ee40-0ffb-4d2f-b08a-3d2f80efdea8	{"reason": null, "status": "COMPLETED", "item_id": "83c587a9-11c7-4784-acd1-b8581c95588e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-21 16:22:14.648069+02
0c3c9e36-77b2-4daf-b2e4-128cbfce99c6	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	64d4e79f-f732-4e0e-9e53-56c9d32a645b	{"reason": null, "status": "IN_PROGRESS", "item_id": "83c587a9-11c7-4784-acd1-b8581c95588e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 15:12:43.229851+02
0a6d4335-c337-45ff-a5df-8827c508d64d	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	64d4e79f-f732-4e0e-9e53-56c9d32a645b	{"reason": null, "status": "COMPLETED", "item_id": "83c587a9-11c7-4784-acd1-b8581c95588e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 15:12:48.035015+02
3266ea0d-3318-4351-9380-d9480ee42718	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	352b07a6-4dfa-4957-ac92-69c6e0533e8f	{"reason": null, "status": "IN_PROGRESS", "item_id": "83c587a9-11c7-4784-acd1-b8581c95588e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 15:44:06.979869+02
2c235766-e4fd-42d2-bb65-89af25d4c5d6	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	352b07a6-4dfa-4957-ac92-69c6e0533e8f	{"reason": null, "status": "COMPLETED", "item_id": "83c587a9-11c7-4784-acd1-b8581c95588e", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": true}	2026-02-22 16:13:35.992667+02
412e0b4d-311b-4bee-a9f4-b152aee1e5c6	ITEM_IN_PROGRESS	CHECKLIST_ITEM	fb3f2525-6df4-41c8-b02c-7bef194e7867	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d"}	2026-02-22 16:14:06.916944+02
8ba0de12-2ed6-4538-808b-2e50abe30bc4	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	9801b203-acf6-4361-8fb6-e69e4523e14a	{"reason": null, "status": "IN_PROGRESS", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:14.229709+02
0efce159-b36e-4992-a781-3b4422c34ecc	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	9801b203-acf6-4361-8fb6-e69e4523e14a	{"reason": null, "status": "COMPLETED", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:19.137373+02
a87fbc37-b793-461e-83e2-81e29dba622b	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	30b2265b-4c95-4629-8302-fe1f24a83411	{"reason": null, "status": "IN_PROGRESS", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:25.761068+02
d215ffef-b874-401d-aee4-c29aae4ecedb	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	30b2265b-4c95-4629-8302-fe1f24a83411	{"reason": null, "status": "COMPLETED", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:30.346507+02
1b4abcf4-d1ac-48af-8558-f6b6d613b299	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	db1cb35e-ff3e-4505-b844-db7231024edb	{"reason": null, "status": "IN_PROGRESS", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:36.894537+02
3fccdfbf-d6ea-4071-810c-2484d61b8317	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	db1cb35e-ff3e-4505-b844-db7231024edb	{"reason": null, "status": "COMPLETED", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:40.426143+02
550378a8-05af-4c1f-ba33-b33d6d9112eb	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	5592de13-1afd-460b-97d1-a4c73504c4b2	{"reason": null, "status": "IN_PROGRESS", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:49.453009+02
d4a543ec-732a-4136-8afd-30335bba7f27	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	5592de13-1afd-460b-97d1-a4c73504c4b2	{"reason": null, "status": "COMPLETED", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:14:54.133684+02
df90636f-ced3-4827-af56-94f69af8992a	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	1db10ce2-a5ef-42bd-8e85-7956274f03c9	{"reason": null, "status": "IN_PROGRESS", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:15:02.887418+02
19b4bcb0-ed05-4b32-a834-4982ab7d7247	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	1db10ce2-a5ef-42bd-8e85-7956274f03c9	{"reason": null, "status": "COMPLETED", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:15:07.718715+02
b519b61c-a8a2-4a33-9a95-3aecd9883407	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	39a6e153-083f-4e33-be7b-141844779aa1	{"reason": null, "status": "IN_PROGRESS", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": false}	2026-02-22 16:15:34.295531+02
fa7f7de9-f025-44be-bc1f-2d10c954bfb2	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	39a6e153-083f-4e33-be7b-141844779aa1	{"reason": null, "status": "COMPLETED", "item_id": "fb3f2525-6df4-41c8-b02c-7bef194e7867", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "all_subitems_done": true}	2026-02-22 16:15:39.275845+02
98412ee5-2be0-4092-a458-6a181999a538	ITEM_IN_PROGRESS	CHECKLIST_ITEM	02625e8d-9e0d-4873-9add-f8b9af9624e8	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d"}	2026-02-22 16:16:04.28615+02
efc063ff-aa26-4027-a9a0-ba61b6076066	ITEM_COMPLETED	CHECKLIST_ITEM	02625e8d-9e0d-4873-9add-f8b9af9624e8	{"timestamp": "2026-02-22T14:16:13.719314+00:00", "item_title": "Post EOD Reports", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-22 16:16:14.061389+02
e47e735e-f1e9-41d0-9577-a3edb56f1841	ITEM_COMPLETED	CHECKLIST_ITEM	02625e8d-9e0d-4873-9add-f8b9af9624e8	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d"}	2026-02-22 16:16:15.363318+02
a751621a-4837-4c4c-87bb-a2976c6afd7e	ITEM_COMPLETED	CHECKLIST_ITEM	fb3f2525-6df4-41c8-b02c-7bef194e7867	{"timestamp": "2026-02-22T14:16:21.716412+00:00", "item_title": "IDC EOD Processes", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-22 16:16:22.0425+02
63fc7ccc-7773-4e4c-9ec4-a646bb431951	ITEM_COMPLETED	CHECKLIST_ITEM	fb3f2525-6df4-41c8-b02c-7bef194e7867	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d"}	2026-02-22 16:16:23.313474+02
6383fcc7-4c72-41a9-8c72-7907add697f8	ITEM_COMPLETED	CHECKLIST_ITEM	83c587a9-11c7-4784-acd1-b8581c95588e	{"timestamp": "2026-02-22T14:16:31.089164+00:00", "item_title": "UAT01 Sandbox", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-22 16:16:31.431306+02
4c314e20-1210-41d7-9adc-74a08ff40bb3	ITEM_COMPLETED	CHECKLIST_ITEM	83c587a9-11c7-4784-acd1-b8581c95588e	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d"}	2026-02-22 16:16:32.744301+02
d4e74cfb-2517-4a5f-aea9-b1b392329f93	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	68e7c6ff-2453-490c-b86d-b1979aefbf9d	{"status": "COMPLETED", "instance_id": "68e7c6ff-2453-490c-b86d-b1979aefbf9d", "total_items": 3, "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 3, "completion_percentage": 100.0, "completed_with_exceptions": false}	2026-02-22 16:16:42.886639+02
8fdf3a71-a4e6-4bbe-9faf-6c9d3e06d681	CHECKLIST_CREATED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"shift": "AFTERNOON", "timestamp": "2026-02-22T15:50:31.516817+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-22", "created_by_username": "ashumba"}	2026-02-22 17:50:31.76281+02
7f10f91e-3d1e-4d73-bf25-15ff257c5921	CHECKLIST_CREATED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "e67e5a68-e838-4729-b667-b39f0f9bd208", "checklist_date": "2026-02-22"}	2026-02-22 17:50:32.754683+02
1dff4aad-70b7-4b2d-92db-21f95506a472	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "timestamp": "2026-02-22T16:04:43.592038+00:00", "checklist_date": "2026-02-22"}	2026-02-22 18:04:43.789309+02
7de7f5fe-3fe8-4328-aa6b-992e25a5e901	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba"}	2026-02-22 18:04:45.691557+02
e8df8560-225a-470e-90f9-18953ad196a4	ITEM_IN_PROGRESS	CHECKLIST_ITEM	f632ef1b-67df-414d-9c72-1e7318c898ed	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-22 18:04:50.805527+02
0731b3b1-ed3f-47af-8172-9b6b68edbd29	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	1609eb23-96f5-4fe0-95b5-462e30e4ec78	{"reason": null, "status": "IN_PROGRESS", "item_id": "f632ef1b-67df-414d-9c72-1e7318c898ed", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:04:58.871988+02
9cb7e46e-fc06-4e99-bde9-b807c836a909	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	1609eb23-96f5-4fe0-95b5-462e30e4ec78	{"reason": null, "status": "COMPLETED", "item_id": "f632ef1b-67df-414d-9c72-1e7318c898ed", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:05:01.533203+02
eb0ed2c5-cf2b-4656-985f-98587b195d4c	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	5e9e7443-e11a-44c1-bfc9-2e28c08b91aa	{"reason": null, "status": "IN_PROGRESS", "item_id": "f632ef1b-67df-414d-9c72-1e7318c898ed", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:05:08.649685+02
ac6ae715-cafb-44b5-a8d3-a371860b04f2	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	5e9e7443-e11a-44c1-bfc9-2e28c08b91aa	{"reason": null, "status": "COMPLETED", "item_id": "f632ef1b-67df-414d-9c72-1e7318c898ed", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:05:12.492411+02
e187d1db-8df7-4e02-82f9-adb91709f295	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	e6c0dbb7-ba82-4408-a56c-4ba48edced64	{"reason": null, "status": "IN_PROGRESS", "item_id": "f632ef1b-67df-414d-9c72-1e7318c898ed", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:05:22.648366+02
9ed7f951-a0b5-4e60-a522-8428a11e331e	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	e6c0dbb7-ba82-4408-a56c-4ba48edced64	{"reason": null, "status": "COMPLETED", "item_id": "f632ef1b-67df-414d-9c72-1e7318c898ed", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": true}	2026-02-22 18:05:26.090013+02
025464c6-399e-4cb5-8520-489c2bdbe3a4	ITEM_IN_PROGRESS	CHECKLIST_ITEM	a934b582-4731-4714-861d-8458f5c87f64	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-22 18:05:34.00648+02
9efc1d29-48f4-41f8-99e4-4baf2133d00a	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	f6488078-0904-4dfe-bdc8-c688c5fbeea3	{"reason": null, "status": "IN_PROGRESS", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:05:40.973218+02
5b7e5bec-f67a-470e-b266-234eff8865e3	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	f6488078-0904-4dfe-bdc8-c688c5fbeea3	{"reason": null, "status": "COMPLETED", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:14:09.260594+02
1dd2101e-b601-4e1e-814f-084b980df04f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	048c01ff-ed3f-4b37-9297-38d3ed52f613	{"reason": null, "status": "IN_PROGRESS", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:14:28.617647+02
83f6149b-8a89-4aab-8148-ec5179ac4025	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	048c01ff-ed3f-4b37-9297-38d3ed52f613	{"reason": null, "status": "COMPLETED", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:34:41.431798+02
af550877-e3c4-4b87-b3cf-b56033de4aa4	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	d4fbc8e8-65a2-4d87-800f-7dc14cff30ea	{"reason": null, "status": "IN_PROGRESS", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 18:34:49.008228+02
ca303e2c-df38-484a-b21a-8abba067f851	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	d4fbc8e8-65a2-4d87-800f-7dc14cff30ea	{"reason": null, "status": "COMPLETED", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 19:05:27.687208+02
d19fa0ee-68e3-4767-b09a-fa57ba8e75b9	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	e91e46d7-4ca0-474c-b965-abdb2213ffec	{"reason": null, "status": "IN_PROGRESS", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 19:05:36.505547+02
a4f6365c-a54c-42e1-a9fc-f21511deff15	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	e91e46d7-4ca0-474c-b965-abdb2213ffec	{"reason": null, "status": "COMPLETED", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 19:14:27.28229+02
dd555d93-fe17-4d1a-b0a5-e41e1644569b	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	0e111b84-2221-4afe-b2fb-f9e7723cfad3	{"reason": null, "status": "IN_PROGRESS", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 19:46:52.40045+02
d9446626-799c-4917-aca8-12b34909c057	ITEM_COMPLETED	CHECKLIST_ITEM	f632ef1b-67df-414d-9c72-1e7318c898ed	{"timestamp": "2026-02-22T17:49:12.844530+00:00", "item_title": "UAT01 Sandbox", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-22 19:49:13.122455+02
24af77d5-a3b4-4a8b-aa7b-7a37f40feb98	ITEM_COMPLETED	CHECKLIST_ITEM	f632ef1b-67df-414d-9c72-1e7318c898ed	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-22 19:49:14.160524+02
680fd752-73c6-4d95-8c12-11295f14a2f1	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	0e111b84-2221-4afe-b2fb-f9e7723cfad3	{"reason": null, "status": "COMPLETED", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 20:04:25.587258+02
c097daf7-d677-4b90-9ec9-820c08afbbb7	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	66afa87a-124c-4600-8a8d-42ba29dfdc39	{"reason": null, "status": "IN_PROGRESS", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": false}	2026-02-22 20:13:48.360188+02
bf61006d-d15d-4ce5-9bda-4c9c0b1859f6	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	66afa87a-124c-4600-8a8d-42ba29dfdc39	{"reason": null, "status": "COMPLETED", "item_id": "a934b582-4731-4714-861d-8458f5c87f64", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "all_subitems_done": true}	2026-02-22 21:41:57.30071+02
f1db6179-d70a-4ce2-a613-4d03077f915a	ITEM_COMPLETED	CHECKLIST_ITEM	a934b582-4731-4714-861d-8458f5c87f64	{"timestamp": "2026-02-22T19:42:38.105983+00:00", "item_title": "IDC EOD Processes", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-22 21:42:38.459619+02
5c3fa6c5-00e7-4ea4-a922-a26ee8825886	ITEM_COMPLETED	CHECKLIST_ITEM	a934b582-4731-4714-861d-8458f5c87f64	{"reason": null, "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-22 21:42:39.824666+02
d9fe24f9-990c-41d2-8b58-88335fab8d21	ITEM_IN_PROGRESS	CHECKLIST_ITEM	c7b453f9-f4a1-4c92-88eb-db46d9bd503f	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-22 21:43:05.616683+02
83ec4e7e-cb8c-4774-9245-b4b028d32863	ITEM_COMPLETED	CHECKLIST_ITEM	c7b453f9-f4a1-4c92-88eb-db46d9bd503f	{"timestamp": "2026-02-22T19:43:29.981636+00:00", "item_title": "Post EOD Reports", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-22 21:43:30.359875+02
3b2a72cc-ceec-462d-a0f9-4682a475278d	ITEM_COMPLETED	CHECKLIST_ITEM	c7b453f9-f4a1-4c92-88eb-db46d9bd503f	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-22 21:43:31.728952+02
1bb646c1-d442-4765-ae3e-8da40393582b	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"shift": "AFTERNOON", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "timestamp": "2026-02-22T19:46:16.690575+00:00", "checklist_date": "2026-02-22"}	2026-02-22 21:46:17.043966+02
ff2f3efe-d6b1-4f11-9854-2fbead87ea93	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga"}	2026-02-22 21:46:20.426895+02
2b21b75d-f6d8-4b4e-a99d-6b9e58c2036d	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"shift": "AFTERNOON", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "timestamp": "2026-02-22T20:11:05.253283+00:00", "checklist_date": "2026-02-22"}	2026-02-22 22:11:05.59986+02
afcb30cf-4a70-458c-903a-7b13ac792876	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo"}	2026-02-22 22:11:09.282109+02
f938d60e-f287-43e3-bde2-03975205203d	CHECKLIST_COMPLETED	CHECKLIST_INSTANCE	22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9	{"status": "COMPLETED", "instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9", "total_items": 3, "completed_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "failed_items": 0, "skipped_items": 0, "has_exceptions": false, "completed_items": 3, "completion_percentage": 100.0, "completed_with_exceptions": false}	2026-02-22 22:11:50.180846+02
29a5c9e8-d34d-49c2-be54-bb5f71bb3763	TEMPLATE_CREATED	CHECKLIST_TEMPLATE	886e8091-6bc1-4505-b395-5e295d5a26a8	{"shift": "NIGHT", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "item_count": 3, "template_name": "NIGHT-SHIFT"}	2026-02-23 01:25:50.198889+02
9e8efa6a-6c61-4a4c-881e-967ccde5c450	HANDOVER_NOTE_CREATED	HANDOVER_NOTE	2b33432c-20ba-4ab4-9317-4c01a3d8a876	{"priority": 4, "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "to_instance_id": "76ef73e5-4f62-423d-92df-9c8dde6e26ac", "from_instance_id": "22650fcf-4f32-4d2f-a80e-a5ee96ab1ad9"}	2026-02-23 01:31:03.308958+02
05b0c742-23e3-4831-866b-ae26d9c13279	CHECKLIST_CREATED	CHECKLIST_INSTANCE	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	{"shift": "MORNING", "timestamp": "2026-02-23T08:52:03.539770+00:00", "created_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-23", "created_by_username": "jchirawo"}	2026-02-23 10:52:03.877441+02
c2c32414-1ece-4362-9979-11427a49b54e	CHECKLIST_CREATED	CHECKLIST_INSTANCE	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-23"}	2026-02-23 10:52:05.341566+02
64645859-33d9-49ed-b762-137d8709da81	ITEM_IN_PROGRESS	CHECKLIST_ITEM	9b080454-6450-48ac-a06b-ced6a518bed3	{"reason": "", "comment": null, "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e"}	2026-02-23 10:52:30.957508+02
d2659dd3-db94-4970-bb1f-02763c915e36	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	01ea2d7e-a30c-4090-8524-55fea73b8730	{"reason": null, "status": "IN_PROGRESS", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 10:53:14.05993+02
dd761de8-e7e3-4dc2-be72-8c7693667d2b	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	01ea2d7e-a30c-4090-8524-55fea73b8730	{"reason": null, "status": "COMPLETED", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 10:53:26.196542+02
d010a77a-3f63-41ab-89ec-8fb97a6412d9	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	47ce4940-71a7-45c3-9019-af74b461e7ca	{"reason": null, "status": "IN_PROGRESS", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:11:07.569847+02
ee8aea08-8cfc-4d09-9f75-5214a1b33330	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	47ce4940-71a7-45c3-9019-af74b461e7ca	{"reason": null, "status": "COMPLETED", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:11:53.849785+02
d6d58e76-e6f4-437a-bd2b-4846bbf39a49	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	b90fb24b-90c4-44bc-a54e-4977ebd8b18f	{"reason": null, "status": "IN_PROGRESS", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:13:03.630018+02
497d7984-4541-4ca3-a349-c57c94eb53f0	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "timestamp": "2026-02-23T09:13:26.219212+00:00", "checklist_date": "2026-02-23"}	2026-02-23 11:13:26.588177+02
2feb9256-7a6c-401a-8f90-d52f15bc3757	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	84ffae9f-67cb-4c55-ac1e-5bdd8815323e	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo"}	2026-02-23 11:13:31.696297+02
d5fb9f4c-86d0-4e80-99b5-83d20a6ef702	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	b90fb24b-90c4-44bc-a54e-4977ebd8b18f	{"reason": null, "status": "COMPLETED", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:15:51.494307+02
9071fe90-bede-4676-a171-0695032a307f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	544c63dc-e70a-4182-8c01-47b2867426e3	{"reason": null, "status": "IN_PROGRESS", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:39:22.945987+02
aa610b3a-b469-4e38-9153-d072545b3487	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	544c63dc-e70a-4182-8c01-47b2867426e3	{"reason": null, "status": "COMPLETED", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:40:26.498878+02
356d7ecc-e78c-4be7-9edb-b6c243ff02f2	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	e9471a88-e8d7-46a7-a2aa-c3e87a480329	{"reason": null, "status": "IN_PROGRESS", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:45:00.229787+02
f12e91f0-aa59-48f7-86b2-0a16cd61fb41	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	e9471a88-e8d7-46a7-a2aa-c3e87a480329	{"reason": null, "status": "COMPLETED", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:45:20.210112+02
34750290-48bd-4b63-88cc-6ffc5f3121cf	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	d8596197-e933-428b-9f6a-b7e15c5e4191	{"reason": null, "status": "IN_PROGRESS", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": false}	2026-02-23 11:51:31.533811+02
b96837a8-7084-45d4-ab4c-4bd12c8a2680	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	d8596197-e933-428b-9f6a-b7e15c5e4191	{"reason": null, "status": "COMPLETED", "item_id": "9b080454-6450-48ac-a06b-ced6a518bed3", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "all_subitems_done": true}	2026-02-23 11:51:56.579938+02
47c7822a-d91a-422a-bcfe-c9848242059c	ITEM_COMPLETED	CHECKLIST_ITEM	98a18692-d7eb-4f41-b941-5995ed236831	{"timestamp": "2026-02-23T10:51:20.213921+00:00", "item_title": "Attend to handover", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-23 12:51:20.461428+02
5d4a077a-5b0b-45a6-b096-1445e4687ca5	ITEM_COMPLETED	CHECKLIST_ITEM	98a18692-d7eb-4f41-b941-5995ed236831	{"timestamp": "2026-02-23T10:51:22.912418+00:00", "item_title": "Attend to handover", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-23 12:51:23.187024+02
3e749e5f-4c2a-4c23-86d2-742e0db275d6	ITEM_COMPLETED	CHECKLIST_ITEM	98a18692-d7eb-4f41-b941-5995ed236831	{"timestamp": "2026-02-23T10:51:26.952799+00:00", "item_title": "Attend to handover", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-23 12:51:27.164798+02
0429e24e-fa12-4ee5-973f-9ce7bdef8329	ITEM_COMPLETED	CHECKLIST_ITEM	98a18692-d7eb-4f41-b941-5995ed236831	{"timestamp": "2026-02-23T10:51:32.998076+00:00", "item_title": "Attend to handover", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "completed_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "completed_by_username": "ashumba"}	2026-02-23 12:51:33.261159+02
a0f6851c-66e3-4f0b-9f9e-c49dec40cc5a	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	cdd0f199-9804-4784-bfac-7cb73efc9431	{"reason": null, "status": "COMPLETED", "item_id": "16dd4e74-1cca-4c14-b596-a05d8f0f74f0", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "6333123f-5e6a-4d40-aef7-58cd30f9d1e1", "all_subitems_done": false}	2026-02-23 13:04:23.218091+02
181e60e9-f379-4ce8-871c-0f8ad60f0f14	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	ecf9bdba-bca3-464b-b3eb-8ea953e7dc03	{"reason": null, "status": "IN_PROGRESS", "item_id": "16dd4e74-1cca-4c14-b596-a05d8f0f74f0", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "6333123f-5e6a-4d40-aef7-58cd30f9d1e1", "all_subitems_done": false}	2026-02-23 13:09:33.864303+02
580ed9f4-b642-4962-b991-52ffe0dba2ed	ITEM_COMPLETED	CHECKLIST_ITEM	9b080454-6450-48ac-a06b-ced6a518bed3	{"timestamp": "2026-02-23T13:06:33.574430+00:00", "item_title": "Confirm RTGS status", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e", "completed_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "completed_by_username": "jchirawo"}	2026-02-23 15:06:33.844725+02
10918fa3-74aa-4ab4-b86b-2f1dfd10b064	ITEM_COMPLETED	CHECKLIST_ITEM	9b080454-6450-48ac-a06b-ced6a518bed3	{"reason": null, "comment": null, "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e"}	2026-02-23 15:06:35.92529+02
389ae49a-679a-42ca-9b82-cfac1d60cbd0	HANDOVER_NOTE_CREATED	HANDOVER_NOTE	6c283465-dc87-4508-aadd-d3594ea1bc60	{"priority": 4, "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "to_instance_id": "3e04dadb-5423-4cd8-a0f8-c489bc35b4bd", "from_instance_id": "84ffae9f-67cb-4c55-ac1e-5bdd8815323e"}	2026-02-23 22:06:02.113664+02
5086c695-acd1-4541-a726-f07e79b032d0	CHECKLIST_CREATED	CHECKLIST_INSTANCE	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	{"shift": "MORNING", "timestamp": "2026-02-24T09:16:46.194040+00:00", "created_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-24", "created_by_username": "jchirawo"}	2026-02-24 11:16:46.41428+02
a5497b75-2447-4349-8131-55881917ee74	CHECKLIST_CREATED	CHECKLIST_INSTANCE	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-24"}	2026-02-24 11:16:47.4984+02
cc10727e-6744-452e-b837-4119b0be11d5	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "timestamp": "2026-02-24T09:17:05.200156+00:00", "checklist_date": "2026-02-24"}	2026-02-24 11:17:05.563263+02
a6ca8325-a6a9-40e1-943e-87bd637d707a	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo"}	2026-02-24 11:17:11.799039+02
0c3199d6-cb66-4030-a737-996f4e885721	ITEM_IN_PROGRESS	CHECKLIST_ITEM	da912ce5-9b66-4c10-ab6e-0ab61c377a06	{"reason": "", "comment": null, "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1"}	2026-02-24 11:19:45.880228+02
4001b8a6-5a88-486e-ae92-5a37c3688a9f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	{"reason": null, "status": "IN_PROGRESS", "item_id": "da912ce5-9b66-4c10-ab6e-0ab61c377a06", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1", "all_subitems_done": false}	2026-02-24 11:20:20.757029+02
e5d3b352-f264-4370-8a68-b90a5e931591	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	d3c9982f-b2fb-49a1-bffa-5e12dbefbab2	{"reason": null, "status": "COMPLETED", "item_id": "da912ce5-9b66-4c10-ab6e-0ab61c377a06", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "instance_id": "5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1", "all_subitems_done": false}	2026-02-24 11:20:35.260757+02
834acf2f-1b3e-4169-a781-948e36cca966	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	5b95006a-4ee9-42f2-8433-9f2a906fc076	{"reason": null, "status": "IN_PROGRESS", "item_id": "da912ce5-9b66-4c10-ab6e-0ab61c377a06", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "instance_id": "5c073ed3-5b62-4868-9d5d-2a9c8e9fe7f1", "all_subitems_done": false}	2026-02-24 11:22:14.300293+02
0ef5d235-af86-41b1-b0bc-3474d43c0b6d	CHECKLIST_CREATED	CHECKLIST_INSTANCE	7162d594-3a2f-4985-9019-dcad712ba7a3	{"shift": "MORNING", "timestamp": "2026-02-24T13:26:02.062515+00:00", "created_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-24", "created_by_username": "jchirawo"}	2026-02-24 15:26:02.428778+02
09a715ad-87e7-42f3-afd5-4047b14129d0	CHECKLIST_CREATED	CHECKLIST_INSTANCE	7162d594-3a2f-4985-9019-dcad712ba7a3	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_id": "2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d", "checklist_date": "2026-02-24"}	2026-02-24 15:26:03.887697+02
164abb65-5754-46eb-870a-0e98e5c47a7d	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "MORNING-SHIFT"}	2026-02-24 18:26:23.27639+02
e1126723-2e8e-4294-88dd-9ce2a1a1dccf	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "MORNING-SHIFT"}	2026-02-24 18:27:23.231909+02
a1e2108f-ead2-4667-993b-c3b63268dbf5	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "MORNING"}	2026-02-24 18:28:37.421489+02
7599b4ad-eb7f-4eb5-bc9e-71fff8618bd7	TEMPLATE_CREATED	CHECKLIST_TEMPLATE	f2fb65b6-b517-4606-b05e-48968132e99f	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "item_count": 8, "template_name": "MORNING-SHIFT"}	2026-02-25 12:54:16.638137+02
11172b98-38af-45e5-8f74-25872a9bfc1b	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	e67e5a68-e838-4729-b667-b39f0f9bd208	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON"}	2026-02-25 12:55:31.431936+02
10f0f82e-0e3c-4d14-a4f6-a605a38a7d45	TEMPLATE_CREATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "item_count": 6, "template_name": "AFTERNOON-SHIFT"}	2026-02-25 13:46:34.215972+02
6d7bed2c-ad13-4c16-9853-58ef05b006d5	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	886e8091-6bc1-4505-b395-5e295d5a26a8	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "NIGHT"}	2026-02-25 15:01:30.044965+02
417dd196-7c87-49be-b921-290e8958ddaf	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	2990cbfe-4c9f-49b4-8d8c-1a5516b0e93d	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "MORNING"}	2026-02-25 15:01:51.161703+02
21f8a56c-c996-4bf1-80eb-ab0039468c11	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	21cf99ee-bdfd-43a9-bbdc-dde669aab884	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "AFTERNOON-SHIFT-OLD"}	2026-02-25 15:01:56.859005+02
058ca717-25ad-415c-bd3a-2d4a963681ac	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	949b7329-a40b-4281-bed9-7fe5e3ca89b9	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "ICT Operations Day Shift (Morning)"}	2026-02-25 15:02:02.990534+02
8e628058-b563-421c-997a-a3cd9fcf2021	TEMPLATE_DELETED	CHECKLIST_TEMPLATE	e67e5a68-e838-4729-b667-b39f0f9bd208	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_name": "AFTERNOON"}	2026-02-25 15:02:28.632414+02
4bd8c2c1-e1b9-4d56-9c88-a8b464ddb5e3	CHECKLIST_CREATED	CHECKLIST_INSTANCE	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	{"shift": "MORNING", "timestamp": "2026-02-25T13:02:40.385787+00:00", "created_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "template_id": "f2fb65b6-b517-4606-b05e-48968132e99f", "checklist_date": "2026-02-25", "created_by_username": "jchirawo"}	2026-02-25 15:02:40.733812+02
0f33d062-e0ef-42d8-b166-e4db2ed55404	CHECKLIST_CREATED	CHECKLIST_INSTANCE	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_id": "f2fb65b6-b517-4606-b05e-48968132e99f", "checklist_date": "2026-02-25"}	2026-02-25 15:02:42.442576+02
e5a32583-0dfa-43d5-9ac2-57106596a16a	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	{"shift": "MORNING", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "timestamp": "2026-02-25T13:03:04.044928+00:00", "checklist_date": "2026-02-25"}	2026-02-25 15:03:04.37489+02
85100487-276b-4eb5-ab41-4f7d7eb4f59b	PARTICIPANT_JOINED	CHECKLIST_INSTANCE	9830d7e6-b0c8-4b0d-9623-c4f9523f581b	{"user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo"}	2026-02-25 15:03:09.222689+02
2119af68-7ff5-4190-9dd9-6f52dadd83d7	ITEM_IN_PROGRESS	CHECKLIST_ITEM	3bc70eb7-1d33-47cf-9115-f114a4130d7f	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:04:03.437684+02
bfbe31ff-1cb5-47e7-9841-c397119cdbcc	ITEM_COMPLETED	CHECKLIST_ITEM	3bc70eb7-1d33-47cf-9115-f114a4130d7f	{"timestamp": "2026-02-25T13:04:09.909425+00:00", "item_title": "Attend to Night-Shift handover", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:04:10.255879+02
e4faa31c-37b1-4f06-9957-5d3662aea56f	ITEM_COMPLETED	CHECKLIST_ITEM	3bc70eb7-1d33-47cf-9115-f114a4130d7f	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:04:11.588598+02
c824648e-30ee-4ff0-9d67-fb4fe6354aac	ITEM_IN_PROGRESS	CHECKLIST_ITEM	621a7a98-a009-4f12-a7d6-2008b8e968ff	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:04:17.467453+02
d22d1470-b167-4cd5-84ff-d8f9fc523b12	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	7b6753a5-790f-4ede-a8b6-1e0cba97374f	{"reason": null, "status": "IN_PROGRESS", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:04:30.211706+02
e41def2e-faa7-43f3-bb23-af8de509d668	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	7b6753a5-790f-4ede-a8b6-1e0cba97374f	{"reason": null, "status": "COMPLETED", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:04:37.946242+02
4a6db341-803d-4aff-818d-baadcdfcd5b4	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	22a3f1f3-0bf3-4720-8de1-d10402d71b99	{"reason": null, "status": "IN_PROGRESS", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:04:56.909771+02
8139ccde-0c7b-4f23-9d7c-d410b46e6c11	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	22a3f1f3-0bf3-4720-8de1-d10402d71b99	{"reason": null, "status": "COMPLETED", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:05:04.909406+02
b2ea10d2-b3b0-4bf6-9ab6-48042f6ef3b8	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	{"reason": null, "status": "IN_PROGRESS", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:05:14.600292+02
55d98a92-6eae-4874-a2c6-e4bd91058fab	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	8e6177ae-5b9d-4d3f-ae6d-f9db7089a2d2	{"reason": null, "status": "COMPLETED", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:05:22.303425+02
b782562f-5305-402c-80ea-3ab8e2ed9f16	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	{"reason": null, "status": "IN_PROGRESS", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:05:32.168213+02
da4eb5ba-33f0-4652-b020-1ff95e061dfd	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	f5b877d0-c8ca-4f1c-abbb-edf6dbb047b5	{"reason": null, "status": "COMPLETED", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:05:40.350588+02
7f664463-a4fe-45c5-b652-0b0b4d9ea9e7	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	73fd3cda-3e6a-4110-95a1-ebe959362d48	{"reason": null, "status": "IN_PROGRESS", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:05:48.707499+02
a4a10b07-6fb3-4b28-9c8b-279c3544e442	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	73fd3cda-3e6a-4110-95a1-ebe959362d48	{"reason": null, "status": "COMPLETED", "item_id": "621a7a98-a009-4f12-a7d6-2008b8e968ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": true}	2026-02-25 15:05:57.179053+02
33bfaef7-7ecc-411b-ab54-24aa1d536915	ITEM_COMPLETED	CHECKLIST_ITEM	621a7a98-a009-4f12-a7d6-2008b8e968ff	{"timestamp": "2026-02-25T13:06:09.599883+00:00", "item_title": "IDC & Core Systems", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:06:09.891173+02
d10eed2d-4b64-4958-a2ee-2355ebd5b593	ITEM_COMPLETED	CHECKLIST_ITEM	621a7a98-a009-4f12-a7d6-2008b8e968ff	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:06:11.209205+02
5752850d-c2f4-478c-9817-b8e9eccaec52	ITEM_IN_PROGRESS	CHECKLIST_ITEM	52fb272f-0005-4b90-9184-b082e0cbe0ff	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:06:21.622571+02
b0779798-986a-4a64-84a9-aee18f7209a4	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	1b97f8be-b0a8-4721-bdbf-5841c39481bc	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:06:31.585992+02
438756db-c309-41ff-b19c-7e22e3dc8a8d	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	1b97f8be-b0a8-4721-bdbf-5841c39481bc	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:06:39.632711+02
7ea64c35-297a-4a0b-9e86-7a8290c83019	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	754626d5-3e9f-473d-9941-f0af57c0e600	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:06:51.911529+02
96112ae6-77f1-420e-b5e6-1b1b3ba85d08	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	754626d5-3e9f-473d-9941-f0af57c0e600	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:07:40.344506+02
adc1f729-8eba-4c42-b756-d5020244e9bd	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	62cdb183-fb29-46de-929e-c1b359692f84	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:07:48.209278+02
fb9aa3aa-53f2-4e8f-9f69-c50d4aa7585a	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	62cdb183-fb29-46de-929e-c1b359692f84	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:07:57.619666+02
da68584b-0350-4359-be68-881798635bea	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	89110614-8636-4ef3-8fb8-374b7b0e67c7	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:09:08.705786+02
8216fd4b-0f43-410a-8b89-4fd268e74e9c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	89110614-8636-4ef3-8fb8-374b7b0e67c7	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:09:14.571107+02
ba1e8bc7-aff8-43ed-b755-40396e33e5ed	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	a8ade57b-b2a9-45eb-9828-35777cd2050a	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:09:28.83629+02
904aa0a9-863b-4940-bc80-43b35be0393c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	a8ade57b-b2a9-45eb-9828-35777cd2050a	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:09:34.457547+02
ce9b4d21-6d96-4c2d-9838-773dec4e6ae1	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	33ba885a-3175-4bb3-8a10-0dd183f4191a	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:09:49.3183+02
8d0caaaf-0dc1-4524-b503-5482940a7915	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	33ba885a-3175-4bb3-8a10-0dd183f4191a	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:09:55.195669+02
c7f2b810-7e41-41bf-b624-c84699f1c26d	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	9411dae5-51b8-4271-bf35-1b0dd8c9727b	{"reason": null, "status": "IN_PROGRESS", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:10:06.171174+02
ac7b937a-f591-4892-8011-60fe9ea2097d	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	9411dae5-51b8-4271-bf35-1b0dd8c9727b	{"reason": null, "status": "COMPLETED", "item_id": "52fb272f-0005-4b90-9184-b082e0cbe0ff", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": true}	2026-02-25 15:10:12.096978+02
75d80ee3-6a90-401f-b844-50d12e4eee6f	ITEM_COMPLETED	CHECKLIST_ITEM	52fb272f-0005-4b90-9184-b082e0cbe0ff	{"timestamp": "2026-02-25T13:10:20.470441+00:00", "item_title": "RTGS & SWIFT Systems", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:10:20.704643+02
039b7623-420c-4a70-a3d6-f8e1ee512adb	ITEM_COMPLETED	CHECKLIST_ITEM	52fb272f-0005-4b90-9184-b082e0cbe0ff	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:10:21.642263+02
376fe554-e1cd-4f1e-8fcf-18b2f3e531e2	ITEM_IN_PROGRESS	CHECKLIST_ITEM	083bd68b-521f-4a52-88d4-b5dcb40ed003	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:10:28.108004+02
f5acfaf2-5b7c-4ad3-872e-0d053f73679d	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	df9d43cd-56b2-47c8-b8a2-961949364be0	{"reason": null, "status": "IN_PROGRESS", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:12:30.643589+02
deb36501-04f9-44ca-ab5d-1f794b490863	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	df9d43cd-56b2-47c8-b8a2-961949364be0	{"reason": null, "status": "COMPLETED", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:12:36.291243+02
e82c04e3-2b4b-4b7a-b985-fbdf68ca5c3d	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	{"reason": null, "status": "IN_PROGRESS", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:12:43.548617+02
f6a9a28f-9f42-4b33-ae04-ca731c161c2c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	f3c5e77b-0375-46b8-8ebe-79ce5b9f0cd8	{"reason": null, "status": "COMPLETED", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:12:48.221185+02
24baa8cc-7cdb-4d1b-a57d-68515c6cecc6	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	ad6c7784-afd1-41c8-a638-178411bba7b7	{"reason": null, "status": "IN_PROGRESS", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:13:09.043903+02
484c3788-6cd6-496a-92e9-98346fcfbb77	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	ad6c7784-afd1-41c8-a638-178411bba7b7	{"reason": null, "status": "COMPLETED", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:13:15.085114+02
b491548c-1951-4b28-b79b-9495c0d0c1c9	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	d7662e18-f88e-41c1-95d5-03c89ce6a944	{"reason": null, "status": "IN_PROGRESS", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:13:23.005867+02
d7368350-aeb0-4571-a04c-59100f6d1d70	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	d7662e18-f88e-41c1-95d5-03c89ce6a944	{"reason": null, "status": "COMPLETED", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:13:28.55133+02
8628ce6e-ba33-48ef-b0fb-f7a2f0cfa692	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	{"reason": null, "status": "IN_PROGRESS", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:13:37.632172+02
17089d61-4a67-4b2a-9cd5-f5092e7357ac	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	8b86190c-39a7-4f0c-aa24-fdfeacced4c2	{"reason": null, "status": "COMPLETED", "item_id": "083bd68b-521f-4a52-88d4-b5dcb40ed003", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": true}	2026-02-25 15:13:43.629911+02
e56c50a7-1e2d-42c7-ab07-26349eadc05d	ITEM_COMPLETED	CHECKLIST_ITEM	083bd68b-521f-4a52-88d4-b5dcb40ed003	{"timestamp": "2026-02-25T13:13:49.203354+00:00", "item_title": "Postilion", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:13:49.433451+02
b38a6fa6-05e8-436e-8860-35fde82ff53e	ITEM_COMPLETED	CHECKLIST_ITEM	083bd68b-521f-4a52-88d4-b5dcb40ed003	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:13:50.418634+02
f5f0a6ee-ed2f-4bd0-a914-fff95e29ca2c	ITEM_IN_PROGRESS	CHECKLIST_ITEM	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:14:00.351208+02
5f3624b9-4c50-4b8a-8d3d-43eb0615636c	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	fa487243-31ae-4432-ac13-5a0b31a41cb5	{"reason": null, "status": "IN_PROGRESS", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:08.05219+02
c3f56c41-8ca4-4a6d-a6e7-5e2a6a61f0ba	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	fa487243-31ae-4432-ac13-5a0b31a41cb5	{"reason": null, "status": "COMPLETED", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:12.780298+02
b716a2d5-925b-4eaa-9809-e239a8d1750d	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	{"reason": null, "status": "IN_PROGRESS", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:21.223349+02
e62eeb27-e451-4695-9f4c-2f57822e95bd	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	1bf0acfd-5824-4375-8ea8-35e75d4cd2c7	{"reason": null, "status": "COMPLETED", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:25.875334+02
a0a8ab43-6f7f-474f-96ac-da824fc6b13c	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	133bf704-6f26-4510-8e9c-887300748937	{"reason": null, "status": "IN_PROGRESS", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:34.111704+02
f72116e2-317d-47b7-83a8-2ad0f0e0bca4	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	133bf704-6f26-4510-8e9c-887300748937	{"reason": null, "status": "COMPLETED", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:39.890417+02
876d4287-3155-40dc-8939-b94902fd23da	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	59106da3-58d2-4ff2-babe-1dce0f815ec3	{"reason": null, "status": "IN_PROGRESS", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:47.386808+02
120aeb36-e8a3-4353-bcf4-adfe0f0cacbb	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	59106da3-58d2-4ff2-babe-1dce0f815ec3	{"reason": null, "status": "COMPLETED", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:14:53.253831+02
47057c42-6412-4970-81c0-b4b0c5834d19	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	fc9f65b7-1c0d-490a-af59-273fe1f06742	{"reason": null, "status": "IN_PROGRESS", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:15:00.408465+02
a8f2624e-84bf-41a2-96ac-b3da7ad76484	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	fc9f65b7-1c0d-490a-af59-273fe1f06742	{"reason": null, "status": "COMPLETED", "item_id": "77c6d6aa-a2cc-4a08-8da1-01aa7166163a", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": true}	2026-02-25 15:15:05.868745+02
9d00ea4d-2795-4f4e-af59-a1c79174f3fa	ITEM_COMPLETED	CHECKLIST_ITEM	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	{"timestamp": "2026-02-25T13:15:16.932289+00:00", "item_title": "Mobile & Digital Banking", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:15:17.167546+02
dd7ab7fe-3a11-49d6-8187-543c2d0b1ca6	ITEM_COMPLETED	CHECKLIST_ITEM	77c6d6aa-a2cc-4a08-8da1-01aa7166163a	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:15:18.099093+02
12223f47-6c7b-47c2-8737-a744aad88275	ITEM_IN_PROGRESS	CHECKLIST_ITEM	37b416ba-106b-493b-8153-57de70bde11b	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:15:29.018597+02
2b8f7373-c6b7-412d-8258-eac67571cf24	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	dd870f20-d032-41d6-9f36-030123168758	{"reason": null, "status": "IN_PROGRESS", "item_id": "37b416ba-106b-493b-8153-57de70bde11b", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:15:36.53903+02
38a32731-a6de-4f2f-aff4-d9e6cf6110e4	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	dd870f20-d032-41d6-9f36-030123168758	{"reason": null, "status": "COMPLETED", "item_id": "37b416ba-106b-493b-8153-57de70bde11b", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:15:42.222064+02
aa4728a0-290e-4ac5-a4d4-4b5fa7e7fe4f	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	cb5f524a-6210-492b-9555-b9aaab05cc87	{"reason": null, "status": "IN_PROGRESS", "item_id": "37b416ba-106b-493b-8153-57de70bde11b", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:15:49.329067+02
8c905795-3d85-44a2-a5a6-3bedd9671c17	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	cb5f524a-6210-492b-9555-b9aaab05cc87	{"reason": null, "status": "COMPLETED", "item_id": "37b416ba-106b-493b-8153-57de70bde11b", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": true}	2026-02-25 15:15:55.101977+02
76787066-4ddf-4cd1-9de6-f3165e7a4d7c	ITEM_COMPLETED	CHECKLIST_ITEM	37b416ba-106b-493b-8153-57de70bde11b	{"timestamp": "2026-02-25T13:16:11.538705+00:00", "item_title": "Help Desk Issues (iSupport & Snow)", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:16:11.78324+02
cec43288-0cc2-42c2-b246-78c6712daeef	ITEM_COMPLETED	CHECKLIST_ITEM	37b416ba-106b-493b-8153-57de70bde11b	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:16:12.790383+02
aaa378ef-c257-4b59-a008-299ac91c8e16	ITEM_IN_PROGRESS	CHECKLIST_ITEM	e169f33a-1198-44d8-b49d-7bab4e74d3f4	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:16:18.534826+02
8c0c0a40-d77b-475d-881b-cba6734aa238	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	c6e1713e-f34d-4a63-8be1-7a19549e33b5	{"reason": null, "status": "IN_PROGRESS", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:16:28.393827+02
031e121b-eef9-4dd9-b1ac-14d12622b13c	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	c6e1713e-f34d-4a63-8be1-7a19549e33b5	{"reason": null, "status": "COMPLETED", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:16:34.117091+02
71c86a64-972c-4623-b65f-1e608c332b8e	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	1044852e-d3da-49b6-b1d2-df5a044c7631	{"reason": null, "status": "IN_PROGRESS", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:17:32.452006+02
b6d077dd-3657-4d03-a749-91fbad90f8c1	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	1044852e-d3da-49b6-b1d2-df5a044c7631	{"reason": null, "status": "COMPLETED", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:17:37.333399+02
c65690fc-ef36-45dc-834c-e7b9c5238f73	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	08f8b70f-8f35-4ad3-809b-e548aa56ae80	{"reason": null, "status": "IN_PROGRESS", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:17:45.40007+02
2f6b1d60-98cf-416e-bc90-a72b4c9dd326	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	08f8b70f-8f35-4ad3-809b-e548aa56ae80	{"reason": null, "status": "COMPLETED", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:17:50.024299+02
127cf6cb-895f-4052-b610-932b472e1257	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	cbc305ef-7534-4f4a-99fd-f28cb19749fc	{"reason": null, "status": "IN_PROGRESS", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:17:58.152145+02
83809d25-3502-4a0d-b6a9-8bbf5c79e8c8	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	cbc305ef-7534-4f4a-99fd-f28cb19749fc	{"reason": null, "status": "COMPLETED", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:18:02.922099+02
da347eba-5aab-460a-ac0c-242056ed8c69	SUBITEM_IN_PROGRESS	CHECKLIST_SUBITEM	70a0cc9d-6f46-4468-8815-cc8168a3fb07	{"reason": null, "status": "IN_PROGRESS", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": false}	2026-02-25 15:18:24.211855+02
d1689e34-a036-4abb-b82a-5c02fcb8e4f3	SUBITEM_COMPLETED	CHECKLIST_SUBITEM	70a0cc9d-6f46-4468-8815-cc8168a3fb07	{"reason": null, "status": "COMPLETED", "item_id": "e169f33a-1198-44d8-b49d-7bab4e74d3f4", "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "all_subitems_done": true}	2026-02-25 15:18:29.933781+02
5e01a17e-de58-492a-b3c9-09ac3dec1c75	ITEM_COMPLETED	CHECKLIST_ITEM	e169f33a-1198-44d8-b49d-7bab4e74d3f4	{"timestamp": "2026-02-25T13:18:35.141021+00:00", "item_title": "Other Services", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:18:35.390343+02
3f2f3ad9-7448-4771-8d38-f3f99b258aba	ITEM_COMPLETED	CHECKLIST_ITEM	e169f33a-1198-44d8-b49d-7bab4e74d3f4	{"reason": null, "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:18:36.386517+02
de00a23e-ddf7-47fd-bac1-c211cfcc4e8b	ITEM_IN_PROGRESS	CHECKLIST_ITEM	ecfaaeb4-1522-42f1-8800-63173f081f43	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:18:46.144829+02
8b54f4e5-b1b4-46b4-9b3e-4959a30a4cf5	ITEM_COMPLETED	CHECKLIST_ITEM	ecfaaeb4-1522-42f1-8800-63173f081f43	{"timestamp": "2026-02-25T13:19:12.551738+00:00", "item_title": "Microsoft Dynamic 365", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b", "completed_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "completed_by_username": "zmalunga"}	2026-02-25 15:19:12.872213+02
bc014bfb-f523-4f7a-86ba-e77644885d0d	ITEM_COMPLETED	CHECKLIST_ITEM	ecfaaeb4-1522-42f1-8800-63173f081f43	{"reason": "", "comment": null, "user_id": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "username": "zmalunga", "instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:19:13.826308+02
7fe5c155-a961-4cd7-94c4-e3d12f4a049b	CHECKLIST_CREATED	CHECKLIST_INSTANCE	f5aa320e-2452-4e65-bcee-ae7f432a1851	{"shift": "AFTERNOON", "timestamp": "2026-02-25T13:28:26.516031+00:00", "created_by": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "template_id": "a4dac958-ef4d-450a-b224-d5e1e0fb0d6f", "checklist_date": "2026-02-25", "created_by_username": "jchirawo"}	2026-02-25 15:28:26.816664+02
4b3ad53c-9f8b-46b2-95b6-f6ae4bf073be	CHECKLIST_CREATED	CHECKLIST_INSTANCE	f5aa320e-2452-4e65-bcee-ae7f432a1851	{"shift": "AFTERNOON", "user_id": "42578c5c-8c58-4fdb-a090-90f581fa6b7c", "username": "jchirawo", "template_id": "a4dac958-ef4d-450a-b224-d5e1e0fb0d6f", "checklist_date": "2026-02-25"}	2026-02-25 15:28:28.024121+02
d4e9ee7c-2d31-4880-8a3c-fee3797f84f9	HANDOVER_NOTE_CREATED	HANDOVER_NOTE	14982a45-e411-4ca8-b4b0-4e5b135db768	{"priority": 4, "created_by": "b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8", "to_instance_id": "f5aa320e-2452-4e65-bcee-ae7f432a1851", "from_instance_id": "9830d7e6-b0c8-4b0d-9623-c4f9523f581b"}	2026-02-25 15:34:42.55737+02
075909a8-fe49-4776-bedd-3526a4672493	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON-SHIFT"}	2026-02-26 07:53:18.53383+02
ca458a42-40ce-4e5a-8bbe-371040199f13	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON-SHIFT"}	2026-02-26 07:53:40.15974+02
839af6ce-50d6-46c0-9743-369b5b9d14ef	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_name": "AFTERNOON-SHIFT"}	2026-02-26 07:54:28.56634+02
000c0744-f7e3-4ba6-9f36-2e4df5c7f9ba	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "items_updated": true, "template_name": "AFTERNOON-SHIFT"}	2026-02-26 09:16:02.632649+02
9c9aae17-a467-4e91-abb2-54e9a2d47639	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "items_updated": true, "template_name": "AFTERNOON-SHIFT"}	2026-02-26 10:31:27.735395+02
458a9ace-887d-4503-bffd-7a248d218f85	TEMPLATE_UPDATED	CHECKLIST_TEMPLATE	a4dac958-ef4d-450a-b224-d5e1e0fb0d6f	{"user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "items_updated": true, "template_name": "AFTERNOON-SHIFT"}	2026-02-26 10:39:30.235823+02
71f0a2c7-5461-4265-8885-1e4d6f45692a	CHECKLIST_CREATED	CHECKLIST_INSTANCE	f7231a9c-56ab-4376-914b-95c29d8ae45e	{"shift": "MORNING", "timestamp": "2026-02-26T09:51:31.343188+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "f2fb65b6-b517-4606-b05e-48968132e99f", "checklist_date": "2026-02-26", "created_by_username": "ashumba"}	2026-02-26 11:51:31.571946+02
997db120-d22e-4f16-94be-1fadb7cebb31	CHECKLIST_CREATED	CHECKLIST_INSTANCE	f7231a9c-56ab-4376-914b-95c29d8ae45e	{"shift": "MORNING", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "f2fb65b6-b517-4606-b05e-48968132e99f", "checklist_date": "2026-02-26"}	2026-02-26 11:51:32.613945+02
ae7e1d8f-b72d-42d4-a6a3-673b4ae98583	CHECKLIST_CREATED	CHECKLIST_INSTANCE	da729dd5-505e-4e9b-96bb-20f4ed68e715	{"shift": "AFTERNOON", "timestamp": "2026-02-26T15:51:22.586490+00:00", "created_by": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "template_id": "a4dac958-ef4d-450a-b224-d5e1e0fb0d6f", "checklist_date": "2026-02-26", "created_by_username": "ashumba"}	2026-02-26 17:51:22.922595+02
86f24a6c-e91e-4ab9-adbe-39249cce4e44	CHECKLIST_CREATED	CHECKLIST_INSTANCE	da729dd5-505e-4e9b-96bb-20f4ed68e715	{"shift": "AFTERNOON", "user_id": "785cfda9-38c7-4b8d-844a-5c8c7672a12b", "username": "ashumba", "template_id": "a4dac958-ef4d-450a-b224-d5e1e0fb0d6f", "checklist_date": "2026-02-26"}	2026-02-26 17:51:24.493284+02
\.


--
-- Data for Name: permissions; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.permissions (id, code, description) FROM stdin;
\.


--
-- Data for Name: playing_with_neon; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.playing_with_neon (id, name, value) FROM stdin;
1	c4ca4238a0	0.9907066
2	c81e728d9d	0.8258733
3	eccbc87e4b	0.43762478
4	a87ff679a2	0.83758396
5	e4da3b7fbb	0.4463238
6	1679091c5a	0.52810234
7	8f14e45fce	0.5638112
8	c9f0f895fb	0.5591125
9	45c48cce2e	0.39499307
10	d3d9446802	0.7520093
\.


--
-- Data for Name: role_permissions; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.role_permissions (role_id, permission_id) FROM stdin;
\.


--
-- Data for Name: roles; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.roles (id, name, description, is_system, is_active, created_at) FROM stdin;
1c0379a3-d179-43f0-a36f-dac6733f7d3e	manager	Manages teams and oversees operational activities	t	t	2026-01-13 18:43:08.40262+02
16491728-1075-4c3f-8905-e6e0974db8ae	admin	Full system administrator with elevated privileges	t	t	2026-01-13 18:43:08.40262+02
e40ccf70-6de5-475e-afe9-1253e9ffef9f	user	Standard application user with basic access	f	t	2026-01-13 18:43:08.40262+02
a3f1f6be-0d20-4732-b3c5-320728f0f87d	staff	Regular operator	f	t	2026-02-07 09:58:56.305825+02
673d115c-2a06-4f15-b145-d27edca600d5	observer	Read-only	f	t	2026-02-07 09:58:56.305825+02
44ecf15d-43e5-4831-b61a-9dd2f9534004	supervisor	Supervisor with override rights	f	t	2026-02-07 09:58:56.305825+02
\.


--
-- Data for Name: scheduled_shifts; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.scheduled_shifts (id, shift_id, user_id, date, start_ts, end_ts, assigned_by, status, metadata, created_at, pattern_id, assignment_id, from_bulk_assign) FROM stdin;
d078a7e8-c087-478c-a213-f034ef66bfe4	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-08 01:21:22.953527+02	\N	\N	f
09da824e-7892-4917-a114-3ce440ae66b7	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
17e38f3f-15f9-46f6-8de6-1d01c8be80f1	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
5eda05a4-8dce-48bd-b9c6-0d896298982d	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
6f894be2-13c5-42bb-ac65-230566c05484	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
8f944407-5ef4-456f-bdfc-bacaa2cdd04c	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
9abacb1b-a154-41dd-9ad4-404826795af4	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
4b2c1de5-6dd0-4476-87b7-4507f5e8395e	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
230ab855-93fa-4fee-be27-3296e79d1270	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
73e3bc84-01e1-4a2b-86ef-403b4ebe92f5	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
811d9166-9439-49e8-99c6-9dfdf4104e83	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
554b5991-66ec-4d68-aa07-120c3f6529a3	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
ee8fe7f2-b2bc-48c4-a440-b38c11259bb5	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
ece12daf-358e-4b14-b559-b90ccc7e9fc2	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
a9bb558c-6d03-4c55-986d-e5b101bd16e4	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
f95b7676-6c7f-4109-8a7c-d1324db68cee	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
985c9e85-9d4d-4466-9d3c-f2b7d0f9eac5	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
48fc120a-90a9-4eb7-830e-5afb65deda80	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
816e2bdc-e580-43e1-b4c7-b843f9d2e134	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
b32b7d71-cec4-4919-b90b-457f3b71a4d5	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
9bce55f4-e050-44cc-98d6-daad70e09354	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
4816a9a4-99bc-4e71-9e31-00d6bafbfef8	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
8caac8ff-ba94-4004-8a53-160a01d3adeb	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
7485625c-e4c2-417c-bf74-749b38717e9e	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
b85bb8ff-851c-41f9-b28a-abe1dd69368f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
4fb7274f-f3f7-46c3-9d7f-f7b59e9c601f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
75f80406-9a92-4135-9b7e-453790ba3c30	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
e6be5be7-78ed-43bc-857e-0c1b2c07c2c6	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
e2a2e0e5-bbb0-431c-9d42-6a5007f132be	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
4b6ebb55-fd66-42b5-b2c1-5d5240f02300	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
9ea0b677-bb91-4eb8-b20e-790c2777a0a0	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
85a88cc3-d57e-4cbf-9821-8596ef840b98	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
fe76ea3b-7b54-4450-b5df-962aa7c800e7	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
5e3b692e-4f99-478e-9dc3-f78ad5fd02b0	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
f5223d6c-6ac2-48ac-9790-bae19bb00968	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-03-31	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
893246ab-3bb3-449b-8809-d59988e6a11d	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
6b438c64-ccc1-496c-ad9e-4076a30cd5a6	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
083ef7d7-808b-4309-957c-2a34d15ff452	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
a8455261-c487-4b52-b6e2-9bf7704be1a4	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
19615433-a694-46fa-b702-6167e53d16de	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
38220de7-00dd-42d8-8996-3a885d8c4755	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
d37adc99-be3e-43f8-807b-5f30982115ce	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
2a18329c-be2c-4895-a574-7eec85fcbd9b	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
5bbcefe4-aef4-4ed1-9168-17d8b8feda4f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
9524e707-abcd-420f-897a-f021b54e7b74	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-14	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
b1aa36e4-fd99-41e9-afe1-7d64f28f7390	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-15	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
d8390c4f-5253-496e-bf25-309963c4aecb	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
952f04b3-8142-4b9b-ad9d-9271539d723e	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
81fda395-1af3-41ce-9fd8-e2712553895f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
0691e407-7fca-4ef2-88aa-0e46855a498f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-21	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
5bd97752-58b5-48aa-baa7-90682106176f	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
a2e6ae47-28d7-40f4-a9e7-a4ee8240016c	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
b547c15c-8393-49e8-993e-cc31e5f41ec7	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
2cad1e56-00b2-4fbc-84a5-9daa0c2d8ab5	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
79b008c9-d0ff-481b-a886-afb2271f62e0	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-28	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
5d60ee77-e0ac-4b00-8626-4352110e088b	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-29	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
b7bf32b3-87b8-44a3-a713-017c17b18979	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-04-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
1c7b263c-2bab-44b0-bf54-dfab5b302e37	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-05-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
5bf95e8b-8725-466e-b0a6-a3d975d9f696	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-05-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
87670089-4ae0-4978-bcf1-da748742f40a	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-05-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
37ee40ab-90f8-43f5-bddd-52c2a3f9bf15	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-05-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
06efe670-ce80-45e5-9605-b16a21644069	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-05-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
360a9413-bdb8-4812-8015-fc1984e26ee0	1	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-05-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	8342f65a-a063-4ef3-9efc-86e06a6937ef	t
dbc0cb26-8e54-4734-b1ce-7511a2fadd90	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
ad90fb3c-b7b2-46f1-b31e-9291639aeddf	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
ef2a62ca-f853-4075-b163-36fd96a191f4	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
cbfead1e-7aee-4a0d-a2e7-534f1d9be544	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
6cebf92d-d96e-4f1b-ad82-8ca5b951894b	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
a61cb550-5a09-4bd3-a6e2-b73925b45c19	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
4c2a46dc-5a69-4848-bf96-412ce365b53d	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
90e575c5-2842-4468-aa15-9d8d266fd49e	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
dab0dc23-98e4-48c9-a58c-5e06131469a1	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
0e445856-1b2c-4065-b889-522708ab104f	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
b2f64600-804c-4964-aaf2-7bcd38ff9089	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
f3f4c364-7f75-4665-b471-c2932f85497e	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
94629b79-a6fb-49fb-9722-ebe51a3cdbfc	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
bf6f70d7-b02f-4ec9-b5ac-aea4d898e408	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
3644d9a3-39f3-4248-8bf9-b82db7172f5c	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
1f57c428-5684-4be0-aec0-9cfb0b1d6e9a	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
543d25bc-9103-4e1c-b250-bed6e3b4905b	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
adacedc9-da65-425b-8f2e-022addcae301	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
7222b596-f4e4-4dc6-8342-7333b852a831	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
94f721e7-ee78-408b-a289-0decb5557d01	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
36c32123-6bd6-4f40-859e-813b1457a69d	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
af68f384-1c82-4bdf-9bf9-54463aecb188	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-03-31	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
38529c84-2503-4785-93df-2aca526ba19b	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
e8874cec-50da-4a2f-8896-01f7b90f1f41	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
bb62aae0-519c-4250-9051-8b9e46e01c54	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
d39971f6-852d-46ef-867a-d7b20622b1c3	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
67f000f4-61d8-4d9d-99eb-796dfef8fc9b	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
f84b77d0-6ad6-442d-8aa1-26816360c475	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
09f126b2-66d6-43e2-89af-fa0ebda829f7	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
b9b22229-b2cd-4cf4-a114-56702345cf40	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
61fb67f2-f3fe-42dd-b68f-d2b5250a9259	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
c7897915-caff-4e58-bfd0-f9e00016cda2	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-14	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
e8d2bef9-eb94-4dc6-b28d-85d93d3c5dc5	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-15	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
3b5cbc5d-96a7-4936-9d8d-35ccf255272b	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
788238dd-d701-4e56-9f3f-eda410796dee	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
1db74884-d401-4c53-a738-0e5bee9a36b4	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
67e258ec-2447-4690-a7f7-fccf462bed00	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-21	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
ce978893-0682-4fa5-9772-eaa948686239	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
9dafb58d-0f3d-4875-88d9-b0cff30dc97e	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
6a0e64f7-b802-4460-92f5-ff1e1ea15ce6	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
d94084ac-d26c-49df-89ff-1743be586924	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
10debdab-bf63-4be5-b1a8-f25bad8120a9	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-28	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
4228c82c-e858-4437-b24c-3d1bf1c75f63	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-29	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
cebd7320-41fa-4de5-ac56-ec1304baf559	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-04-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
fb70c242-fbf7-4e85-9551-d90670feea4c	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-05-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
686af296-b545-47ed-9008-e44da4fbf3f2	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-05-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
f3d1bdc1-42e5-477e-89da-cfdb88c33cce	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-05-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
0284fe10-9355-4841-ae7c-e0644f272b00	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-05-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
0202e2f2-6f1d-4838-b01f-3e35f66f0085	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-05-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
051ad8a9-7516-4e5b-8407-216584536e2c	1	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-05-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	f7163b8a-e73b-4a13-89ae-92ff7de854fa	t
dcd03e1e-6c42-47f9-bf72-22ae4bd78bee	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
60251ff7-9f99-4bba-b210-e405a648f16d	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
842f2900-a19d-461e-afdb-c4658f0f113d	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
e0c21c65-d423-4e04-bd24-af62115913e2	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
ab59ea26-4d5a-4158-ad59-831f7444505d	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
fba87083-5838-4fa9-9a17-06494db5514c	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
8c50ddf4-ad00-4a7d-aad0-ad94778eb035	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
47ebc345-b2d3-4c35-afd6-688110c75fe5	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
9890b80f-0e50-40c4-9e34-063ab23c642b	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
961711ed-761b-4ad9-bf2a-9686e577305b	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
8400d687-a64d-45cc-b329-dc913cb5ee67	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
87f0f30c-1f62-4537-818d-34a284d784c9	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
e556f1a4-89b4-478d-901e-0306f48e4e46	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
fd52406f-8576-41a3-abdb-631fe1e850e1	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
fc7db088-611b-47a0-abe9-d6a64bf13176	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-02-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
cc417c26-a3ea-4f5b-9d63-5919d6bc35ff	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
6379e4dd-daf6-4eb3-ad65-0ea834cb2ab7	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
973863d8-fecf-4e58-bc42-ac4cab664dae	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
b0dca7ff-15b9-4184-b8e5-52beac690599	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
defe8f5a-e9c2-4ced-b851-4756d77a9cf1	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
b6663aa1-1433-4424-ad69-decad6df2007	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
9ca5762e-6f9e-45a7-907b-746cc9370388	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
8bf76f85-6e8c-4f40-8aa4-3958290764bb	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
07af9229-c427-41e4-a48b-2836d6fe7d09	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
9c19142a-fcfa-429d-a966-5dbf0864866d	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
4ebc1588-e27a-4986-95af-8edf411a0c58	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
1f52f8da-ac8e-4118-b16b-219eba463ad0	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
ebc54404-a21c-4cd5-aaa4-45a99d5a69f5	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
147a2342-516f-46bf-8296-65f785277193	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
96a8ca01-28fc-4425-a9e4-65ce85b4d70a	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
b029d472-15d2-400e-8986-d88c655598d0	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
0c44be25-b27b-43b1-980a-e11a3e75db00	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
0e43b431-27f6-4c6e-814d-8a39a6ff47bc	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
5ac5a8ee-f1e5-4a55-84f8-e685e7c53d4c	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
6dd53995-3d31-44af-81e3-13408152f7d3	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
e147387d-23e6-4b7a-8548-951f65b6c32b	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
e399959e-0dc4-41cf-916b-4fedef191d77	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-03-31	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
50e48ee9-5e50-4ffa-828c-812ef7f32e79	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
d199680e-fb73-4a8b-ba8f-abd338cab6e9	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
3e7cec84-009e-4676-8b02-57b35ba4f2e7	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
b6c4b53b-ce63-471c-b753-fd77b336146e	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
44131176-7f77-4647-916f-8151ea75e7e1	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
63617d66-b864-47b6-bf3e-d1695669e925	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
f97bd8ee-2d14-4579-89b4-d35661f5fd96	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
b7856c7a-7fad-41a4-a884-8b106ffc0b30	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
77d3d85e-443b-4c0e-97ab-ff094d9aedc0	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
8b207251-8644-4ca9-bb6f-4bf5a7b77414	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-14	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
724ae531-17d3-4dac-b535-2d8eafa10e37	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-15	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
7b11bfd0-ad8f-4b00-b6f0-c1d8822f21b8	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
2db6733f-9840-47e2-9f93-6446d2f5b196	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
2aa7d109-db56-4d3f-8c5a-ba8e43f89878	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
25156680-b13a-4bb4-9583-2bc3d088f207	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-21	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
838670d4-ce08-42f7-b8d1-ce9a736a2c54	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
6db3890d-9ce4-48c7-8c96-24bea2185efe	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
19b6ec83-b68f-4c56-b6f5-030ede6918b9	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
99f9e58a-60da-40a0-b8fe-c9091e02cb0a	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
15ce5c2d-43f6-4932-8ac4-1bfd52b59633	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-28	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
5a86d3c0-b50f-4d72-9861-163a55bd3f5b	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-29	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
69458835-62d4-4d1e-a04f-ade6192373d4	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-04-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
5763f1fd-f373-4aca-9bcd-25b1e41ec179	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-05-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
78db324b-0db2-4641-a254-878f266e8272	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-05-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
8f52ee15-375e-48d6-b519-4ea8ecfeeb24	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-05-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
f7bf8ca0-42b8-45da-bf85-ded555c5fca4	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-05-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
ddb8d244-87b5-4d6b-b1bc-fd4b36735b9b	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-05-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
f88aa0c4-a5c6-4dd1-bbd5-f545c543ac6b	1	96c2e457-4a66-48ab-9f09-646d229c55c9	2026-05-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	t
1defa55b-a67c-4e24-bce2-bd84ee571a19	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
cdc843f8-beb7-4a12-822f-452278faa01b	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
a4098657-1ced-44df-b2bd-1101be8415d6	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
a794c725-0180-4a62-b33e-f2381b78ab46	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
a5dfe33d-2eb7-488f-9b4e-fe7d728848b1	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
3b9b428c-107f-4099-ad57-5d58eb5664cf	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
42f8c789-3dac-424c-8ca9-64b16327f49a	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
06797f76-0b5a-4d01-9fbb-3ba71aca1ac4	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
a4b56b1b-d512-4e02-8f68-392e6b22819f	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
5edd2370-ea5e-4170-a73c-47650c617960	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
eb5b54a2-3f6e-485e-a220-42d68550e6a4	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
95a4531f-de2a-4f8a-bfcc-3da656781b3a	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
9e0e49e3-be0d-4ddb-a4fd-e0d8fe36225b	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
dc7bfe29-c4da-4cef-a0c2-275719967e78	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
9722a21d-5783-4986-899b-f2215cc96b15	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-02-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
34e3995e-db8c-4ce7-8ffe-18e5908449df	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
a24ce818-6f45-443e-baec-31cf4cd222fc	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
08c737cb-9052-4d67-9e4e-a201ac05b6cb	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
2c964343-0659-4838-baed-66ba5c88d12b	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
1461a044-4fe1-4a55-b203-b02e07dc5556	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
29679815-12b2-4ff1-9aee-108acf95a624	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
30c3ea3d-4978-45cd-8e7c-8c1baccfa8de	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
ecfed7ee-5cc7-4ef3-a085-9d5fba1bbadc	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
05f24488-8fb6-40e3-8177-3b81532e276e	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
cfd4b354-22f4-45ec-860a-5a8d776a3dfd	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
7cfad31f-29dc-41e6-9d24-374b2195c636	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
8f8189c7-fc26-49ee-bd0a-f80abb3ceb5e	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
188df47f-7720-4cf0-9e30-0aa9abce4be5	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
5cb99958-0099-4e34-8264-53555674f1d5	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
27e1ebee-d07c-4ae0-9c39-7600ad453a5c	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
d5a96b05-34eb-40ae-9b23-8c28762b8bc4	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
650bc0de-2db9-431e-9d87-c5f7b04329d1	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
7acdd2de-3fac-4ffc-a7d3-3c747d1beb06	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
e96d1de6-2718-46c5-89bf-d0fd5b872737	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
641770cc-ea18-456c-ba8e-0a504b3f9b4a	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
fa85d212-7019-4138-ad5a-96c162ef47dc	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
c6612646-4cc0-4657-bb57-6d66e4784e76	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-03-31	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
bea8bd04-8819-4027-9e75-7e0456f89076	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
b98dffc6-f562-4d89-8374-71d28377c454	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
bb4bd8e5-28bd-474e-8c0f-2877f6942cbe	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
9429d956-c175-4003-8dde-c91d25168464	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
684956e9-7c28-4dab-9fbc-2993bad76d6f	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
28a04955-f1b6-416d-9751-012428415a5f	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
62123264-3200-4c48-bdfe-d46628a1d404	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
936791ca-8555-40a8-adcb-699d4ef38844	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
3ba7fffa-7538-4c2b-b95e-7adf36479185	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
3f01a340-b631-4790-9afc-50e628d5fbcc	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-14	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
2e622a9c-5a22-4e5a-8bc4-e2487ef76a80	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-15	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
7e153a5f-604d-448a-bd8b-4b5ef324507e	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
e45731e0-7cbd-4f69-ab32-6230f6787bca	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
6c2ff0e7-4f3c-4828-82a0-4a969ab7d040	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
a31b740f-dbc0-4b04-a878-abfebdb9685d	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-21	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
0cb82d51-8fbc-4f92-920e-225f842bc69d	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
f4f13fc7-76a3-4388-a361-a9e9496d06e0	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
7a536a7c-f943-4e64-8357-301274e9824f	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
14381740-309b-415a-b048-1668394289af	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
d230c028-b256-4ea9-9c24-9f74de6df18b	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-28	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
339f05a2-f15c-410f-b11a-a880a49f7c34	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-29	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
bafc043c-d050-458d-8cc2-b3f3ff88f09d	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-04-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
3d8491c6-7ebf-4625-b440-2194edda9307	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-05-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
801b39e6-60e3-40dd-a495-8f3fc90640a3	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-05-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
b5abce28-f350-4af3-ac1c-81705e835e98	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-05-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
bec900ce-36ce-497d-b5f0-f338a416b196	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-05-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
3fa63d0f-20af-485a-9858-a4474b54acb9	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-05-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
6d6670e3-0ea2-4aaa-918d-a48b8204e858	1	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	2026-05-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	t
93ffd7f9-8ea9-494e-b12e-e51f5cb1185c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
1bb90d09-1982-474a-a98f-58edc12d837b	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
876355af-6d62-4924-aa19-425ef0909545	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
98bd888d-6a8c-4983-9393-c309870542ac	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
2a0d01e9-5fec-4303-addb-0a8502a942c3	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
76f4d491-8c67-4781-9db6-2e86d6bb619c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
020e4097-49ce-43a6-ac3f-cbf32f327ebd	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
f4e75467-b76b-4c62-9c1b-a02cf2e345a6	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
892e7082-2d34-4f1d-a478-ef19aa9a8c2c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
2f1886b5-7d88-4817-8148-3a5e1c0be499	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
40f10a6c-716c-4537-bb18-c6a851cd8eb3	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
fc841293-7471-4133-9214-8e09f8afa345	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
4aaf87c8-787e-4225-9767-386a54725fd6	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
76999905-683a-4290-bc15-d397a9ad9ae8	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-02-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
a7ba196d-a939-4cb5-9d1d-1897cc183e59	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
a1dfb8fc-20a6-487f-aae4-ab9199e22893	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
5588ee68-e576-4fd8-96c8-c0a0247b1120	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
cc07df45-0ce9-47aa-9e02-82f1176ab76f	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
936f4ac4-88df-4abb-8804-fc1f7bb0ba2e	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
6e88b47c-0b8f-4a40-a81c-25a3196fc606	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
029a6ee1-1055-4582-988d-ea76d5c7e72e	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
dd0d0a18-07cc-46a7-be2c-c29ed04c58ab	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
609d2b9c-cc2b-4b5a-ae5a-11ebbaa00113	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
c8069f1b-444c-4338-9ce8-d69e84e35586	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
a3eb3059-6d1a-471c-89a8-4959f2c76a4a	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
1118e709-4809-4575-920a-0cb7ae38c149	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
58f428c1-3189-4826-be84-3e63c3e47466	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
baffa589-0679-490b-8c13-6026b9fb7b5a	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
e9b6d10c-daf8-4604-a950-9a4e5dd662c3	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
a7ceff72-aa91-40db-8859-8a2ce075f31f	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
95163213-375f-40f3-834c-8dd23fcac579	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
13255ea5-954a-4864-9476-1da124222747	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
707026c2-80ff-449e-bbf6-57bc2294b780	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
33723c91-d881-4df5-87a8-e2fdd7741713	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
c123335d-0eee-46b7-81a4-daa35315f07d	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
bb80f47e-74a1-44cf-893f-618a7555a503	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-03-31	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
de54ad58-c4a5-40ae-b4fa-2aafaebac5a1	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
94204fa1-676a-4022-8f9a-d2ad24b2f7e8	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
dc625b19-8b86-4313-9307-8e77d95f3dc2	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
6e8a4d83-44c1-4b67-afaf-af242ded55d9	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
1f3313f2-f205-403a-924d-3df872c540b5	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
0f3fa32c-a739-4906-8446-03ea612154a7	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
0795a7ce-5e03-4ba6-805f-6b0e4dcde698	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
42c5ec39-3334-47eb-a666-e0f73bf9af66	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
1307786b-202a-4b38-a9dd-985a5495c3b7	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
977c191b-ab8c-4ea9-b256-0a130cab8c7c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-14	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
f12d57f5-986a-4167-a14f-1d5e832b2dc9	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-15	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
6530d56c-4146-4c3a-87a7-9d8abf028da1	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
5ff7fad4-966d-4191-9726-4b88b50cc79c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
3f5fc730-f240-497a-ba2e-80661d9f70cf	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
7435dc1b-0706-47a5-81ef-b39640eec90c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-21	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
6b32ffdc-212c-45f0-b2fb-1f62230716be	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
6a51fd46-fd6c-49d2-9303-9eb91233b804	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
4b6574b4-d4a5-4865-a327-496dc1daacad	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
a985a608-e555-4473-a5e2-9579cd9a4464	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
dcd3b6f4-0c81-4329-b380-8a0b46292669	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-28	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
da806217-2db5-4890-839b-4f6244d352b1	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-29	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
d523a2af-d7b4-416f-a3d5-80bc51c288f0	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-04-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
4c3b5112-59a5-437b-8649-63f59531d0e0	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-05-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
5a8f719f-bd17-4fa3-b32d-b4dabf09e58c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-05-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
e098217f-ca01-488a-8ed2-bef688158880	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-05-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
32325859-4d54-4ec6-a203-254f74ae56e4	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-05-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
98598214-20dd-440f-a334-cfb22a72e79e	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-05-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
ae873eee-3bef-4099-81d0-6d3d6937dc2c	1	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	2026-05-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	28952c4f-b134-459c-8baa-48c9691b4e0f	t
9b51a90d-daf1-4924-b99a-1632e189e848	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
8fc3640d-c87e-4342-9277-dcca241fcdeb	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
374ee14e-1c27-4285-b7bd-910ccfd8e877	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
82239883-db32-481d-b8c8-27be4439bc8a	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
9bc3e4fa-5042-4b1e-a615-8c9d8a2cd9bc	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
209fe207-8cf1-4f3f-b289-68830c2d1d81	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
b292c49c-d549-4912-8616-d9fdd8aa0bdc	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
a07bcad2-1a11-47fc-b315-7ae01e265eb9	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
e38eb9dd-6d34-4225-9d14-f94d980ce9a3	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
3b536c40-e350-4b28-9b4c-610038ea6d5f	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
502c9328-4bfc-4139-8fd7-d1ce4e97f162	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
71bf7892-3998-48db-bd7d-52c3d8f33cc8	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
42f077a7-a1f2-45f1-9871-e3a05af743ff	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
e7848e96-d381-4e38-a6e4-519ef7b596f0	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
3b582171-0cfb-4bde-9703-d11a3fc5aebf	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-02-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
c0f59b84-a3e1-4b82-bdf2-76efaf41a19a	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
ba215126-8ddf-4016-a52c-42fda8b72a34	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
c3285f3e-808b-4f6d-be05-f9ea4b8fe799	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
ef73800c-6c74-443b-a0e1-2d110935d56b	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
2611c059-e792-4a52-8238-9dda85408746	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
7966f145-abb7-4713-b856-22d2912a66ab	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
f17fd8d6-2a29-4c2c-81c0-20d083fb9320	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
84977f79-1515-429d-9f3b-d56c8d5bb02f	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-11	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
b9bb9cbc-addc-4384-a332-413d21cf753d	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-12	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
5f4f8209-8b38-47f9-9e68-76a13b35b2fc	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
9530775d-5a75-4e68-88ca-d762ac6c996f	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
a54aeace-8465-4cb6-bb2b-40306e1dada5	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
86c7d095-17b6-4977-a65d-e5a52923101e	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-18	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
39df7ee9-cb00-4a48-90c9-b612af674f0f	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-19	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
24134e75-c222-4c72-b9d4-548b91a0d4c8	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
d064f36f-9782-44f8-a3a0-9713a3e6d1c2	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
4c106bed-2381-4cfe-a989-ca47d320a53b	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
62b3322e-f427-4c11-975d-0fc8d9ebca40	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-25	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
dde02ddd-5535-46b5-a1ff-94fff94b260c	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-26	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
11c7da2a-13f9-4cef-8295-d45591ea93c4	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
8f92fab3-0919-426d-9837-a262f1710969	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
7d7afa3e-b6c5-4ea9-b6e5-9e686af0bdbe	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-03-31	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
b553ff26-1635-43fd-ac94-45c645da05f9	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
be63b438-a7f3-40c3-b34a-928097368695	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-02	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
8fe6d231-fd84-48a0-834e-72605e906715	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-03	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
6045e6d8-6967-4ac5-bd84-94f4a39ce0c1	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
2afe8042-fb4e-4ef8-bdfc-1ad561dcbcad	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
5631750a-fff3-482e-a9b2-6b8cc735e8e2	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
c965b72d-c3db-4e4d-b151-9393a43a4575	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-09	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
a7d8fb97-e48b-4f51-9b6f-b25070af34dd	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-10	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
2c9c9788-6388-4710-a42c-de3c9066eeb1	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-13	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
05611887-9e23-4753-ac2e-86b0105fb92c	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-14	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
aa41c63b-33e6-486d-92f4-4113df132a84	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-15	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
52cb31d5-ef3e-4258-ada0-b1c76cc150a1	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-16	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
9cf5ee04-cc76-4264-8249-eec8aec4bbcc	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-17	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
4508d499-e470-44e0-aa93-3f71d4882453	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-20	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
bb86a877-6821-483a-a5ad-a263da3c41d0	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-21	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
28c4a9ef-967f-432e-9a00-d80a4a8ab348	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
0497b6a2-afbc-4054-85ad-06fd24873f35	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-23	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
0e9a104c-4413-4dca-83b0-975ddd462182	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-24	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
3f607352-cf54-4dd5-99a2-43dea91f0774	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-27	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
f7f581cc-638e-40a3-ac0b-1f08c2b4efe3	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-28	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
edae7728-5d84-4c80-84b2-c56729c1a740	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-29	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
5cf4dae2-7d1c-4148-87af-e39c1d932810	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-04-30	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
0872d969-7ebf-4557-9ab2-d5e8b2d1f201	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-05-01	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
4b234625-2745-4ffe-8709-7f3c829ba167	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-05-04	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
808944c7-ff3d-4c85-b507-5ca8f10f2596	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-05-05	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
8fe5625e-bf3a-4dfe-bd43-7944fe66b2cf	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-05-06	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
f3ecae43-0073-438d-a325-25254f854d3c	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-05-07	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
76952152-b0dd-4579-b797-68eb183b1407	1	17d5e39a-e211-41cf-ad3f-1516a581c133	2026-05-08	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-09 09:47:47.639206+02	cbadbade-5bd2-4eae-8a13-00f68d8ca821	e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	t
ad38e81d-e415-4044-8ff3-a1b7051b4279	3	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22	\N	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	ASSIGNED	\N	2026-02-20 19:59:47.158419+02	c6c37ad0-45d2-4f16-a2b3-497b546cd267	e2965fd8-d279-4c21-9372-9f2a3ffbc9f4	t
\.


--
-- Data for Name: sections; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.sections (id, section_name, manager_id) FROM stdin;
7bd4144d-68d8-4ac3-897d-245941612daf	SysOps	\N
3a4da78a-0a0b-4f6f-b06b-7544f46d9da5	SupportOps	\N
eac885bd-66d5-42a1-a3e1-2988bca62727	Infrastructure	\N
a13a6988-6f3d-4c5a-a61d-581325ff0f09	Helpdesk	\N
9b565248-c624-4249-b5e9-1de2f3c4bc40	Information Security	\N
bab78605-c0c1-4261-81ee-52661b4753d1	Digital Dev	\N
78691452-6865-4da0-95ad-e675fd469e18	AI & Data	\N
1de280bc-d5b6-454a-8390-59222065e895	Projects	\N
d174eed9-7408-491e-8405-815f0b96d840	Issuing & Acquiring	\N
\.


--
-- Data for Name: shift_exceptions; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.shift_exceptions (id, user_id, exception_date, shift_id, is_day_off, reason, created_by, created_at) FROM stdin;
\.


--
-- Data for Name: shift_pattern_days; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.shift_pattern_days (id, pattern_id, day_of_week, shift_id, is_off_day, metadata) FROM stdin;
7700ae4f-3f4d-4412-b0eb-be04464e12be	b63dff53-93d7-47b7-82a8-5a53a938f87b	0	1	f	\N
67231120-afb6-4220-ad0f-996c95fd5708	b63dff53-93d7-47b7-82a8-5a53a938f87b	1	2	f	\N
2ba2cb8e-5d81-44c2-9c74-c3cbb24a178f	b63dff53-93d7-47b7-82a8-5a53a938f87b	2	3	f	\N
2c5566e2-3c3a-4f37-b716-db1c6957562c	b63dff53-93d7-47b7-82a8-5a53a938f87b	3	1	f	\N
dd07dc0b-9502-4675-b98b-99dd151408af	b63dff53-93d7-47b7-82a8-5a53a938f87b	4	2	f	\N
39ae9b03-7065-46ea-9e05-f8106bc479a4	b63dff53-93d7-47b7-82a8-5a53a938f87b	5	3	f	\N
2af45a1c-a723-4806-84cb-8959d540581a	b63dff53-93d7-47b7-82a8-5a53a938f87b	6	1	f	\N
68615aab-2384-4d3c-b5ae-5bc48f72c1fd	cbadbade-5bd2-4eae-8a13-00f68d8ca821	1	1	f	\N
7f75f754-9935-46e9-9090-ffe071c95ad3	cbadbade-5bd2-4eae-8a13-00f68d8ca821	2	1	f	\N
294001d6-51e2-4688-89f8-0fa35de7ae2e	cbadbade-5bd2-4eae-8a13-00f68d8ca821	3	1	f	\N
d9ed20c0-2b99-4f52-8e82-e7c593e60555	cbadbade-5bd2-4eae-8a13-00f68d8ca821	4	1	f	\N
66a7b47d-8743-4458-a6ba-8008e30396ef	cbadbade-5bd2-4eae-8a13-00f68d8ca821	5	1	f	\N
7f5eb400-1fd5-42c1-9291-85084c409fc2	cbadbade-5bd2-4eae-8a13-00f68d8ca821	6	\N	t	\N
c7af9ec8-79d4-4dd9-8026-fac2f8fc3ce6	cbadbade-5bd2-4eae-8a13-00f68d8ca821	0	\N	t	\N
4a9bde82-bfce-4a95-b5c5-84fdd900c26b	c6c37ad0-45d2-4f16-a2b3-497b546cd267	1	\N	t	\N
9459d0c2-79c5-4578-ab27-406fc432ce1e	c6c37ad0-45d2-4f16-a2b3-497b546cd267	2	\N	t	\N
1c8fb6ae-b2ec-420a-9b30-0172e8406426	c6c37ad0-45d2-4f16-a2b3-497b546cd267	3	\N	t	\N
a2623e48-27be-4cbd-ab83-866215a48738	c6c37ad0-45d2-4f16-a2b3-497b546cd267	4	\N	t	\N
c1e106b4-0802-4721-9622-a42a8933fc16	c6c37ad0-45d2-4f16-a2b3-497b546cd267	5	3	f	\N
91f48a8c-6760-4e1e-a181-769059319656	c6c37ad0-45d2-4f16-a2b3-497b546cd267	6	3	f	\N
9f702f63-0d10-4cc7-81d1-75de5a36de7e	c6c37ad0-45d2-4f16-a2b3-497b546cd267	0	3	f	\N
\.


--
-- Data for Name: shift_patterns; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.shift_patterns (id, name, description, section_id, pattern_type, metadata, created_by, created_at, updated_at) FROM stdin;
cbadbade-5bd2-4eae-8a13-00f68d8ca821	Standard Weekday Morning	Monday-Friday Morning (07:00-15:00), Weekends Off	7bd4144d-68d8-4ac3-897d-245941612daf	FIXED	{"shift_type": "WEEKDAY_MORNING", "display_color": "#00f2ff"}	\N	2026-02-08 02:14:38.882328+02	2026-02-08 02:14:38.882328+02
b63dff53-93d7-47b7-82a8-5a53a938f87b	Standard Rotating 3-Shift	Rotates through MORNING → AFTERNOON → NIGHT every 3 days	7bd4144d-68d8-4ac3-897d-245941612daf	ROTATING	{"cycle_days": 3, "shift_type": "ROTATING_3SHIFT", "display_color": "#00ff88"}	\N	2026-02-08 02:14:38.882328+02	2026-02-08 02:14:38.882328+02
c6c37ad0-45d2-4f16-a2b3-497b546cd267	Weekend Night Coverage	Friday Night, Saturday Night, Sunday Night (23:00-07:00)	7bd4144d-68d8-4ac3-897d-245941612daf	FIXED	{"shift_type": "WEEKEND_NIGHT", "display_color": "#ff00ff"}	\N	2026-02-08 02:14:38.882328+02	2026-02-08 02:14:38.882328+02
\.


--
-- Data for Name: shifts; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.shifts (id, name, start_time, end_time, timezone, color, metadata, created_at) FROM stdin;
1	MORNING	07:00:00	15:00:00	UTC	#00f2ff	{"shift_type": "MORNING", "description": "Morning Shift", "display_order": 1}	2026-02-08 01:17:39.681694+02
2	AFTERNOON	15:00:00	23:00:00	UTC	#00ff88	{"shift_type": "AFTERNOON", "description": "Afternoon Shift", "display_order": 2}	2026-02-08 01:17:48.460946+02
3	NIGHT	23:00:00	07:00:00	UTC	#ff00ff	{"shift_type": "NIGHT", "description": "Night Shift", "display_order": 3}	2026-02-08 01:17:54.970607+02
\.


--
-- Data for Name: state_transition_rules; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.state_transition_rules (id, entity_type, from_status, to_status, allowed_roles, requires_comment, requires_approval, cooldown_seconds, created_at, allows_roles) FROM stdin;
1c10e758-f81b-4e2c-99fb-2723c5ca8a79	CHECKLIST_INSTANCE	OPEN	IN_PROGRESS	\N	f	f	0	2026-01-18 16:59:44.242244+02	\N
5d9cbd64-fc28-43ed-b9d5-865eb2a2771c	CHECKLIST_INSTANCE	IN_PROGRESS	PENDING_REVIEW	\N	f	f	0	2026-01-18 16:59:44.242244+02	\N
6ed11a0b-576a-47ec-b33f-3c17908d2ae3	CHECKLIST_INSTANCE	PENDING_REVIEW	COMPLETED	{00000000-0000-0000-0000-000000000000}	f	t	0	2026-01-18 16:59:44.242244+02	\N
ea7dd17e-1a0c-435f-b6ab-f4efa2fd92ca	CHECKLIST_INSTANCE	IN_PROGRESS	COMPLETED_WITH_EXCEPTIONS	\N	t	f	0	2026-01-18 16:59:44.242244+02	\N
360d2814-3237-496e-9fcb-9be09fdaad30	CHECKLIST_INSTANCE	PENDING_REVIEW	COMPLETED_WITH_EXCEPTIONS	{00000000-0000-0000-0000-000000000000}	t	t	0	2026-01-18 16:59:44.242244+02	\N
85df22ed-2e74-4a30-a04d-fe712edac22d	CHECKLIST_INSTANCE	OPEN	CLOSED_BY_EXCEPTION	{00000000-0000-0000-0000-000000000000}	t	t	0	2026-01-18 16:59:44.242244+02	\N
da6d6ba5-3806-4aca-ab63-7b569bc42680	CHECKLIST_INSTANCE	IN_PROGRESS	CLOSED_BY_EXCEPTION	{00000000-0000-0000-0000-000000000000}	t	t	0	2026-01-18 16:59:44.242244+02	\N
f59c1cd3-bdb8-4992-8ace-52d656c1e232	CHECKLIST_INSTANCE	COMPLETED	IN_PROGRESS	{}	t	t	0	2026-01-18 16:59:44.242244+02	\N
f838a519-4792-4667-b40f-0b1c7b15c4e9	CHECKLIST_INSTANCE	COMPLETED_WITH_EXCEPTIONS	IN_PROGRESS	{}	t	t	0	2026-01-18 16:59:44.242244+02	\N
2fe71141-bbfa-4086-881d-46ba4822d510	CHECKLIST_ITEM	PENDING	IN_PROGRESS	\N	f	f	0	2026-02-06 13:41:33.288794+02	\N
b25c98a7-8106-4197-aebb-4a5ae9c60f04	CHECKLIST_ITEM	IN_PROGRESS	COMPLETED	\N	f	f	0	2026-02-06 13:41:33.288794+02	\N
cf7697cd-e32c-4b5e-9f1e-5302d7538cea	CHECKLIST_ITEM	IN_PROGRESS	SKIPPED	\N	t	f	0	2026-02-06 13:41:33.288794+02	\N
e1b03905-652d-4a28-be08-7fa4bacf6fe5	CHECKLIST_ITEM	IN_PROGRESS	FAILED	\N	t	f	0	2026-02-06 13:41:33.288794+02	\N
59e78d97-e77d-48d7-8930-cf7bc3eb259b	CHECKLIST_ITEM	PENDING	SKIPPED	\N	t	f	0	2026-02-06 13:41:33.288794+02	\N
f0ee3a3f-c27e-41e1-81c2-5aab570fb1af	CHECKLIST_ITEM	PENDING	FAILED	\N	t	f	0	2026-02-06 13:41:33.288794+02	\N
\.


--
-- Data for Name: user_days_off; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_days_off (id, user_id, start_date, end_date, reason, status, approved_by, notes, created_at, updated_at) FROM stdin;
0794d808-e858-47e2-a9a6-71b015ce565f	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-14	2026-02-15	Personal	APPROVED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	2026-02-09 10:19:33.732914+02	2026-02-09 10:19:33.732914+02
09cc2d61-9cc9-416c-91b0-1f9df1f42d62	42578c5c-8c58-4fdb-a090-90f581fa6b7c	2026-02-16	2026-03-06	Vacation	APPROVED	785cfda9-38c7-4b8d-844a-5c8c7672a12b	\N	2026-02-09 11:54:26.257076+02	2026-02-09 11:54:26.257076+02
\.


--
-- Data for Name: user_departments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_departments (user_id, department_id) FROM stdin;
\.


--
-- Data for Name: user_operational_streaks; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_operational_streaks (id, user_id, current_streak_days, longest_streak_days, perfect_shifts_count, total_points, shift_completion_rate, last_shift_date, updated_at) FROM stdin;
\.


--
-- Data for Name: user_roles; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_roles (user_id, role_id, assigned_at, assigned_by) FROM stdin;
9f26123c-ffbb-409f-b438-85c2ebebe7cb	16491728-1075-4c3f-8905-e6e0974db8ae	2026-01-14 14:18:12.860215+02	9f26123c-ffbb-409f-b438-85c2ebebe7cb
785cfda9-38c7-4b8d-844a-5c8c7672a12b	16491728-1075-4c3f-8905-e6e0974db8ae	2026-02-07 21:52:11.820796+02	\N
5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	e40ccf70-6de5-475e-afe9-1253e9ffef9f	2026-02-08 13:24:41.477753+02	\N
a329bf34-855f-48e6-881f-58db4b537322	e40ccf70-6de5-475e-afe9-1253e9ffef9f	2026-02-08 13:25:46.904789+02	\N
17d5e39a-e211-41cf-ad3f-1516a581c133	e40ccf70-6de5-475e-afe9-1253e9ffef9f	2026-02-08 13:26:54.463317+02	\N
96c2e457-4a66-48ab-9f09-646d229c55c9	e40ccf70-6de5-475e-afe9-1253e9ffef9f	2026-02-08 19:20:49.68851+02	\N
b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	e40ccf70-6de5-475e-afe9-1253e9ffef9f	2026-02-10 12:05:43.970987+02	\N
bac306fe-425f-4579-9a5c-c88c69e7a0ce	e40ccf70-6de5-475e-afe9-1253e9ffef9f	2026-02-20 20:04:53.347565+02	\N
42578c5c-8c58-4fdb-a090-90f581fa6b7c	16491728-1075-4c3f-8905-e6e0974db8ae	2026-02-22 21:48:15.791543+02	\N
\.


--
-- Data for Name: user_shift_assignments; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.user_shift_assignments (id, user_id, shift_pattern_id, assigned_by, start_date, end_date, notes, status, created_at, updated_at) FROM stdin;
8342f65a-a063-4ef3-9efc-86e06a6937ef	785cfda9-38c7-4b8d-844a-5c8c7672a12b	cbadbade-5bd2-4eae-8a13-00f68d8ca821	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09	\N	\N	ACTIVE	2026-02-09 09:47:47.639206+02	2026-02-09 09:47:47.639206+02
f7163b8a-e73b-4a13-89ae-92ff7de854fa	42578c5c-8c58-4fdb-a090-90f581fa6b7c	cbadbade-5bd2-4eae-8a13-00f68d8ca821	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09	\N	\N	ACTIVE	2026-02-09 09:47:47.639206+02	2026-02-09 09:47:47.639206+02
ed33d1a4-9b7f-4ebd-a585-6182ba1adf7a	96c2e457-4a66-48ab-9f09-646d229c55c9	cbadbade-5bd2-4eae-8a13-00f68d8ca821	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09	\N	\N	ACTIVE	2026-02-09 09:47:47.639206+02	2026-02-09 09:47:47.639206+02
060aec1f-6c1a-4b07-9a81-c6976a4f3ad7	5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	cbadbade-5bd2-4eae-8a13-00f68d8ca821	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09	\N	\N	ACTIVE	2026-02-09 09:47:47.639206+02	2026-02-09 09:47:47.639206+02
28952c4f-b134-459c-8baa-48c9691b4e0f	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	cbadbade-5bd2-4eae-8a13-00f68d8ca821	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09	\N	\N	ACTIVE	2026-02-09 09:47:47.639206+02	2026-02-09 09:47:47.639206+02
e19dc2d7-f1ff-4c1b-a5da-a21309e67a60	17d5e39a-e211-41cf-ad3f-1516a581c133	cbadbade-5bd2-4eae-8a13-00f68d8ca821	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-09	\N	\N	ACTIVE	2026-02-09 09:47:47.639206+02	2026-02-09 09:47:47.639206+02
e2965fd8-d279-4c21-9372-9f2a3ffbc9f4	785cfda9-38c7-4b8d-844a-5c8c7672a12b	c6c37ad0-45d2-4f16-a2b3-497b546cd267	785cfda9-38c7-4b8d-844a-5c8c7672a12b	2026-02-22	2026-02-22	\N	ACTIVE	2026-02-20 19:59:47.158419+02	2026-02-20 19:59:47.158419+02
\.


--
-- Data for Name: users; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.users (id, username, email, first_name, last_name, password_hash, is_active, is_locked, is_flagged, created_at, updated_at, last_login_at, created_by, section_id, department_id) FROM stdin;
9f26123c-ffbb-409f-b438-85c2ebebe7cb	sentinel_admin	admin@sentinelops.local	Sentinel	Admin	$2b$12$tazgSOCe6IsVz/KSJ21wQup2ynbYNcxVpM8j246KePdML4XVYrmvK	t	f	f	2026-01-14 14:18:12.860215+02	2026-01-14 14:18:12.860215+02	\N	9f26123c-ffbb-409f-b438-85c2ebebe7cb	\N	\N
785cfda9-38c7-4b8d-844a-5c8c7672a12b	ashumba	ashumba@afcholdings.co.zw	Adonis	Shumba	$2b$12$HY5GXDLu3X2.yPOF3C0NROnZGBtY3AwXFzikHeERqt6X7Lz4PlGFi	t	f	f	2026-01-14 14:23:52.95131+02	2026-02-07 21:52:11.820796+02	\N	785cfda9-38c7-4b8d-844a-5c8c7672a12b	7bd4144d-68d8-4ac3-897d-245941612daf	1
5613fa59-97f5-4d5e-8711-0fc0f4f3ae1b	lchingwaru	lchingwaru@afcholdings.co.zw	Lynn	Chungwaru	$2b$12$aFJCcIaxuX..xQcBkORACuFs0Z.lPdjKJI5VoLmpaH8gYpI4w9v.a	t	f	f	2026-02-08 13:24:41.477753+02	2026-02-08 13:24:41.477753+02	\N	\N	7bd4144d-68d8-4ac3-897d-245941612daf	1
a329bf34-855f-48e6-881f-58db4b537322	lchikanza	lchikanza@afcholdings.co.zw	Leon	Chikanza	$2b$12$RnAhnlLLiSMLCvVXBuDXOOe859XiFC5eDLoaYxaGW6cD.y2Q1.HUu	t	f	f	2026-02-08 13:25:46.904789+02	2026-02-08 13:25:46.904789+02	\N	\N	7bd4144d-68d8-4ac3-897d-245941612daf	1
17d5e39a-e211-41cf-ad3f-1516a581c133	rmaturu	rmaturu@afcholdings.co.zw	Robin	Maturu	$2b$12$/E9CM4v6h3Tb7Ra9h9pZdOpJwKGsWGAH.sCwLdxDMu.rmZeyyuzhW	t	f	f	2026-02-08 13:26:54.463317+02	2026-02-08 13:26:54.463317+02	\N	\N	7bd4144d-68d8-4ac3-897d-245941612daf	1
96c2e457-4a66-48ab-9f09-646d229c55c9	tmandioma	tmandioma@afcholdings.co.zw	Takudzwa	Mandioma	$2b$12$1J.EKE8J7BdG768By4EnHupWpSS4J0pJ3GJVG/0imsvWhjat4lXHO	t	f	f	2026-02-08 19:20:49.68851+02	2026-02-08 19:20:49.68851+02	\N	\N	7bd4144d-68d8-4ac3-897d-245941612daf	1
b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	zmalunga	zmalunga@afcholdings.co.zw	Zviko	Malunga	$2b$12$n/jRLt9mZEpdNw9oqQDgM.87o01.zoZpSs5OMJjbt1XlicmSPQEkC	t	f	f	2026-02-02 19:56:07.528935+02	2026-02-10 12:05:43.970987+02	\N	b822f2f4-bd0e-4d98-86b5-6b4e0604e7e8	7bd4144d-68d8-4ac3-897d-245941612daf	1
bac306fe-425f-4579-9a5c-c88c69e7a0ce	klisimati	klisimati@afcholdings.co.zw	Keznet	Lisimati	$2b$12$fUijOqcWcTkmgDLBL/.6uuygSo8ogg2dD/1TJnXJ/j4Y8WLh/nzAa	t	f	f	2026-02-20 20:04:53.347565+02	2026-02-20 20:04:53.347565+02	\N	\N	7bd4144d-68d8-4ac3-897d-245941612daf	1
42578c5c-8c58-4fdb-a090-90f581fa6b7c	jchirawo	jchirawo@afcholdings.co.zw	Jacob	Chirawo	$2b$12$6dlryoLIjo16ztYVvjZDj.V9IBEi3wDR9SfLELVlTeVzsLKyMvwCC	t	f	f	2026-02-08 11:43:19.186557+02	2026-02-22 21:48:15.791543+02	\N	\N	7bd4144d-68d8-4ac3-897d-245941612daf	1
\.


--
-- Name: department_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.department_id_seq', 2, true);


--
-- Name: playing_with_neon_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.playing_with_neon_id_seq', 10, true);


--
-- Name: shifts_id_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.shifts_id_seq', 3, true);


--
-- Name: auth_events auth_events_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auth_events
    ADD CONSTRAINT auth_events_pkey PRIMARY KEY (id);


--
-- Name: auth_sessions auth_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auth_sessions
    ADD CONSTRAINT auth_sessions_pkey PRIMARY KEY (id);


--
-- Name: checklist_instance_items checklist_instance_items_instance_id_template_item_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_items
    ADD CONSTRAINT checklist_instance_items_instance_id_template_item_id_key UNIQUE (instance_id, template_item_id);


--
-- Name: checklist_instance_items checklist_instance_items_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_items
    ADD CONSTRAINT checklist_instance_items_pkey PRIMARY KEY (id);


--
-- Name: checklist_instance_subitems checklist_instance_subitems_instance_item_id_sort_order_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_subitems
    ADD CONSTRAINT checklist_instance_subitems_instance_item_id_sort_order_key UNIQUE (instance_item_id, sort_order);


--
-- Name: checklist_instance_subitems checklist_instance_subitems_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_subitems
    ADD CONSTRAINT checklist_instance_subitems_pkey PRIMARY KEY (id);


--
-- Name: checklist_instances checklist_instances_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instances
    ADD CONSTRAINT checklist_instances_pkey PRIMARY KEY (id);


--
-- Name: checklist_instances checklist_instances_template_id_checklist_date_shift_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instances
    ADD CONSTRAINT checklist_instances_template_id_checklist_date_shift_key UNIQUE (template_id, checklist_date, shift);


--
-- Name: checklist_item_activity checklist_item_activity_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_item_activity
    ADD CONSTRAINT checklist_item_activity_pkey PRIMARY KEY (id);


--
-- Name: checklist_overrides checklist_overrides_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_overrides
    ADD CONSTRAINT checklist_overrides_pkey PRIMARY KEY (id);


--
-- Name: checklist_participants checklist_participants_instance_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_participants
    ADD CONSTRAINT checklist_participants_instance_id_user_id_key UNIQUE (instance_id, user_id);


--
-- Name: checklist_participants checklist_participants_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_participants
    ADD CONSTRAINT checklist_participants_pkey PRIMARY KEY (id);


--
-- Name: checklist_scheduled_events checklist_scheduled_events_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_scheduled_events
    ADD CONSTRAINT checklist_scheduled_events_pkey PRIMARY KEY (id);


--
-- Name: checklist_template_items checklist_template_items_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_template_items
    ADD CONSTRAINT checklist_template_items_pkey PRIMARY KEY (id);


--
-- Name: checklist_template_subitems checklist_template_subitems_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_template_subitems
    ADD CONSTRAINT checklist_template_subitems_pkey PRIMARY KEY (id);


--
-- Name: checklist_template_subitems checklist_template_subitems_template_item_id_sort_order_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_template_subitems
    ADD CONSTRAINT checklist_template_subitems_template_item_id_sort_order_key UNIQUE (template_item_id, sort_order);


--
-- Name: checklist_templates checklist_templates_name_shift_version_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_templates
    ADD CONSTRAINT checklist_templates_name_shift_version_key UNIQUE (name, shift, version);


--
-- Name: checklist_templates checklist_templates_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_templates
    ADD CONSTRAINT checklist_templates_pkey PRIMARY KEY (id);


--
-- Name: department department_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.department
    ADD CONSTRAINT department_pkey PRIMARY KEY (id);


--
-- Name: department_sections department_sections_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.department_sections
    ADD CONSTRAINT department_sections_pkey PRIMARY KEY (department_id, section_id);


--
-- Name: gamification_scores gamification_scores_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.gamification_scores
    ADD CONSTRAINT gamification_scores_pkey PRIMARY KEY (id);


--
-- Name: handover_notes handover_notes_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.handover_notes
    ADD CONSTRAINT handover_notes_pkey PRIMARY KEY (id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: ops_events ops_events_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.ops_events
    ADD CONSTRAINT ops_events_pkey PRIMARY KEY (id);


--
-- Name: permissions permissions_code_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_code_key UNIQUE (code);


--
-- Name: permissions permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_pkey PRIMARY KEY (id);


--
-- Name: playing_with_neon playing_with_neon_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.playing_with_neon
    ADD CONSTRAINT playing_with_neon_pkey PRIMARY KEY (id);


--
-- Name: role_permissions role_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_pkey PRIMARY KEY (role_id, permission_id);


--
-- Name: roles roles_name_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_name_key UNIQUE (name);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- Name: scheduled_shifts scheduled_shifts_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_pkey PRIMARY KEY (id);


--
-- Name: scheduled_shifts scheduled_shifts_shift_id_user_id_date_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_shift_id_user_id_date_key UNIQUE (shift_id, user_id, date);


--
-- Name: sections sections_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.sections
    ADD CONSTRAINT sections_pkey PRIMARY KEY (id);


--
-- Name: shift_exceptions shift_exceptions_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_exceptions
    ADD CONSTRAINT shift_exceptions_pkey PRIMARY KEY (id);


--
-- Name: shift_exceptions shift_exceptions_user_id_exception_date_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_exceptions
    ADD CONSTRAINT shift_exceptions_user_id_exception_date_key UNIQUE (user_id, exception_date);


--
-- Name: shift_pattern_days shift_pattern_days_pattern_id_day_of_week_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_pattern_days
    ADD CONSTRAINT shift_pattern_days_pattern_id_day_of_week_key UNIQUE (pattern_id, day_of_week);


--
-- Name: shift_pattern_days shift_pattern_days_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_pattern_days
    ADD CONSTRAINT shift_pattern_days_pkey PRIMARY KEY (id);


--
-- Name: shift_patterns shift_patterns_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_patterns
    ADD CONSTRAINT shift_patterns_pkey PRIMARY KEY (id);


--
-- Name: shifts shifts_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shifts
    ADD CONSTRAINT shifts_pkey PRIMARY KEY (id);


--
-- Name: state_transition_rules state_transition_rules_entity_type_from_status_to_status_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.state_transition_rules
    ADD CONSTRAINT state_transition_rules_entity_type_from_status_to_status_key UNIQUE (entity_type, from_status, to_status);


--
-- Name: state_transition_rules state_transition_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.state_transition_rules
    ADD CONSTRAINT state_transition_rules_pkey PRIMARY KEY (id);


--
-- Name: user_days_off user_days_off_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_days_off
    ADD CONSTRAINT user_days_off_pkey PRIMARY KEY (id);


--
-- Name: user_departments user_departments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_departments
    ADD CONSTRAINT user_departments_pkey PRIMARY KEY (user_id, department_id);


--
-- Name: user_operational_streaks user_operational_streaks_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_operational_streaks
    ADD CONSTRAINT user_operational_streaks_pkey PRIMARY KEY (id);


--
-- Name: user_operational_streaks user_operational_streaks_user_id_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_operational_streaks
    ADD CONSTRAINT user_operational_streaks_user_id_key UNIQUE (user_id);


--
-- Name: user_roles user_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (user_id, role_id);


--
-- Name: user_shift_assignments user_shift_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_shift_assignments
    ADD CONSTRAINT user_shift_assignments_pkey PRIMARY KEY (id);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: users users_username_key; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_username_key UNIQUE (username);


--
-- Name: idx_activity_created_at_desc; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_activity_created_at_desc ON public.checklist_item_activity USING btree (created_at DESC);


--
-- Name: idx_activity_instance_item; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_activity_instance_item ON public.checklist_item_activity USING btree (instance_item_id, created_at DESC);


--
-- Name: idx_activity_user_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_activity_user_id ON public.checklist_item_activity USING btree (user_id);


--
-- Name: idx_auth_events_event_type; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_auth_events_event_type ON public.auth_events USING btree (event_type);


--
-- Name: idx_auth_events_user_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_auth_events_user_id ON public.auth_events USING btree (user_id);


--
-- Name: idx_auth_sessions_revoked; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_auth_sessions_revoked ON public.auth_sessions USING btree (revoked_at);


--
-- Name: idx_auth_sessions_user_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_auth_sessions_user_id ON public.auth_sessions USING btree (user_id);


--
-- Name: idx_checklist_instance_subitems_created_by; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instance_subitems_created_by ON public.checklist_instance_subitems USING btree (completed_by);


--
-- Name: idx_checklist_instance_subitems_instance_item_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instance_subitems_instance_item_id ON public.checklist_instance_subitems USING btree (instance_item_id);


--
-- Name: idx_checklist_instance_subitems_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instance_subitems_status ON public.checklist_instance_subitems USING btree (instance_item_id, status);


--
-- Name: idx_checklist_instances_date_shift; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instances_date_shift ON public.checklist_instances USING btree (checklist_date, shift);


--
-- Name: idx_checklist_instances_section; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instances_section ON public.checklist_instances USING btree (section_id);


--
-- Name: idx_checklist_instances_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instances_status ON public.checklist_instances USING btree (status) WHERE (status <> 'COMPLETED'::public.checklist_status);


--
-- Name: idx_checklist_instances_template_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_instances_template_id ON public.checklist_instances USING btree (template_id);


--
-- Name: idx_checklist_template_items_template_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_template_items_template_id ON public.checklist_template_items USING btree (template_id);


--
-- Name: idx_checklist_template_subitems_sort_order; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_template_subitems_sort_order ON public.checklist_template_subitems USING btree (template_item_id, sort_order);


--
-- Name: idx_checklist_template_subitems_template_item_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_template_subitems_template_item_id ON public.checklist_template_subitems USING btree (template_item_id);


--
-- Name: idx_checklist_templates_section; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_checklist_templates_section ON public.checklist_templates USING btree (section_id);


--
-- Name: idx_gamification_scores_user_date; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_gamification_scores_user_date ON public.gamification_scores USING btree (user_id, awarded_at DESC);


--
-- Name: idx_instance_items_completed_at; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_instance_items_completed_at ON public.checklist_instance_items USING btree (completed_at) WHERE (status = 'COMPLETED'::public.item_status);


--
-- Name: idx_instance_items_instance_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_instance_items_instance_id ON public.checklist_instance_items USING btree (instance_id);


--
-- Name: idx_instance_items_instance_status; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_instance_items_instance_status ON public.checklist_instance_items USING btree (instance_id, status);


--
-- Name: idx_instance_items_template_item_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_instance_items_template_item_id ON public.checklist_instance_items USING btree (template_item_id);


--
-- Name: idx_notifications_created_read; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_notifications_created_read ON public.notifications USING btree (created_at DESC) WHERE (is_read = false);


--
-- Name: idx_notifications_role_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_notifications_role_id ON public.notifications USING btree (role_id);


--
-- Name: idx_notifications_user_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_notifications_user_id ON public.notifications USING btree (user_id);


--
-- Name: idx_ops_events_created_at; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_ops_events_created_at ON public.ops_events USING btree (created_at DESC);


--
-- Name: idx_ops_events_entity_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_ops_events_entity_id ON public.ops_events USING btree (entity_id);


--
-- Name: idx_ops_events_event_type; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_ops_events_event_type ON public.ops_events USING btree (event_type);


--
-- Name: idx_participants_instance_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_participants_instance_id ON public.checklist_participants USING btree (instance_id);


--
-- Name: idx_participants_user_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_participants_user_id ON public.checklist_participants USING btree (user_id);


--
-- Name: idx_scheduled_events_datetime; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_scheduled_events_datetime ON public.checklist_scheduled_events USING btree (event_datetime);


--
-- Name: idx_scheduled_shifts_assignment; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_scheduled_shifts_assignment ON public.scheduled_shifts USING btree (assignment_id);


--
-- Name: idx_scheduled_shifts_by_date; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_scheduled_shifts_by_date ON public.scheduled_shifts USING btree (date);


--
-- Name: idx_scheduled_shifts_by_user_date; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_scheduled_shifts_by_user_date ON public.scheduled_shifts USING btree (user_id, date);


--
-- Name: idx_scheduled_shifts_date_shift_id; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_scheduled_shifts_date_shift_id ON public.scheduled_shifts USING btree (date, shift_id);


--
-- Name: idx_scheduled_shifts_pattern; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_scheduled_shifts_pattern ON public.scheduled_shifts USING btree (pattern_id);


--
-- Name: idx_sections_name; Type: INDEX; Schema: public; Owner: postgres
--

CREATE UNIQUE INDEX idx_sections_name ON public.sections USING btree (lower(section_name));


--
-- Name: idx_shift_exceptions_user_date; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_shift_exceptions_user_date ON public.shift_exceptions USING btree (user_id, exception_date);


--
-- Name: idx_shift_pattern_days_pattern; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_shift_pattern_days_pattern ON public.shift_pattern_days USING btree (pattern_id);


--
-- Name: idx_shift_patterns_section; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_shift_patterns_section ON public.shift_patterns USING btree (section_id);


--
-- Name: idx_user_days_off_dates; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_user_days_off_dates ON public.user_days_off USING btree (user_id, start_date, end_date);


--
-- Name: idx_user_shift_assignments_pattern; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_user_shift_assignments_pattern ON public.user_shift_assignments USING btree (shift_pattern_id);


--
-- Name: idx_user_shift_assignments_user; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_user_shift_assignments_user ON public.user_shift_assignments USING btree (user_id);


--
-- Name: idx_users_department; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_users_department ON public.users USING btree (department_id);


--
-- Name: idx_users_section; Type: INDEX; Schema: public; Owner: postgres
--

CREATE INDEX idx_users_section ON public.users USING btree (section_id);


--
-- Name: v_active_checklists _RETURN; Type: RULE; Schema: public; Owner: postgres
--

CREATE OR REPLACE VIEW public.v_active_checklists AS
 SELECT ci.id,
    ci.shift,
    ci.checklist_date,
    ci.status,
    count(DISTINCT cp.user_id) AS participant_count,
    count(DISTINCT
        CASE
            WHEN (cii.status = 'COMPLETED'::public.item_status) THEN cii.id
            ELSE NULL::uuid
        END) AS completed_items,
    count(DISTINCT
        CASE
            WHEN (cii.status = 'PENDING'::public.item_status) THEN cii.id
            ELSE NULL::uuid
        END) AS pending_items,
    count(DISTINCT
        CASE
            WHEN (cii.status = 'SKIPPED'::public.item_status) THEN cii.id
            ELSE NULL::uuid
        END) AS skipped_items,
    count(DISTINCT
        CASE
            WHEN (cii.status = 'FAILED'::public.item_status) THEN cii.id
            ELSE NULL::uuid
        END) AS failed_items
   FROM ((public.checklist_instances ci
     LEFT JOIN public.checklist_participants cp ON ((ci.id = cp.instance_id)))
     LEFT JOIN public.checklist_instance_items cii ON ((ci.id = cii.instance_id)))
  WHERE (ci.status = ANY (ARRAY['OPEN'::public.checklist_status, 'IN_PROGRESS'::public.checklist_status, 'PENDING_REVIEW'::public.checklist_status]))
  GROUP BY ci.id, ci.shift, ci.checklist_date, ci.status
  ORDER BY ci.shift_start DESC;


--
-- Name: auth_events auth_events_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auth_events
    ADD CONSTRAINT auth_events_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: auth_sessions auth_sessions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auth_sessions
    ADD CONSTRAINT auth_sessions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: checklist_instance_items checklist_instance_items_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_items
    ADD CONSTRAINT checklist_instance_items_instance_id_fkey FOREIGN KEY (instance_id) REFERENCES public.checklist_instances(id) ON DELETE CASCADE;


--
-- Name: checklist_instance_items checklist_instance_items_template_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_items
    ADD CONSTRAINT checklist_instance_items_template_item_id_fkey FOREIGN KEY (template_item_id) REFERENCES public.checklist_template_items(id) ON DELETE RESTRICT;


--
-- Name: checklist_instance_subitems checklist_instance_subitems_instance_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_subitems
    ADD CONSTRAINT checklist_instance_subitems_instance_item_id_fkey FOREIGN KEY (instance_item_id) REFERENCES public.checklist_instance_items(id) ON DELETE CASCADE;


--
-- Name: checklist_instances checklist_instances_section_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instances
    ADD CONSTRAINT checklist_instances_section_id_fkey FOREIGN KEY (section_id) REFERENCES public.sections(id);


--
-- Name: checklist_instances checklist_instances_template_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instances
    ADD CONSTRAINT checklist_instances_template_id_fkey FOREIGN KEY (template_id) REFERENCES public.checklist_templates(id) ON DELETE RESTRICT;


--
-- Name: checklist_item_activity checklist_item_activity_instance_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_item_activity
    ADD CONSTRAINT checklist_item_activity_instance_item_id_fkey FOREIGN KEY (instance_item_id) REFERENCES public.checklist_instance_items(id) ON DELETE CASCADE;


--
-- Name: checklist_item_activity checklist_item_activity_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_item_activity
    ADD CONSTRAINT checklist_item_activity_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: checklist_overrides checklist_overrides_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_overrides
    ADD CONSTRAINT checklist_overrides_instance_id_fkey FOREIGN KEY (instance_id) REFERENCES public.checklist_instances(id) ON DELETE CASCADE;


--
-- Name: checklist_overrides checklist_overrides_supervisor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_overrides
    ADD CONSTRAINT checklist_overrides_supervisor_id_fkey FOREIGN KEY (supervisor_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: checklist_participants checklist_participants_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_participants
    ADD CONSTRAINT checklist_participants_instance_id_fkey FOREIGN KEY (instance_id) REFERENCES public.checklist_instances(id) ON DELETE CASCADE;


--
-- Name: checklist_participants checklist_participants_participant_section_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_participants
    ADD CONSTRAINT checklist_participants_participant_section_id_fkey FOREIGN KEY (participant_section_id) REFERENCES public.sections(id);


--
-- Name: checklist_participants checklist_participants_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_participants
    ADD CONSTRAINT checklist_participants_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: checklist_scheduled_events checklist_scheduled_events_template_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_scheduled_events
    ADD CONSTRAINT checklist_scheduled_events_template_item_id_fkey FOREIGN KEY (template_item_id) REFERENCES public.checklist_template_items(id) ON DELETE CASCADE;


--
-- Name: checklist_template_items checklist_template_items_template_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_template_items
    ADD CONSTRAINT checklist_template_items_template_id_fkey FOREIGN KEY (template_id) REFERENCES public.checklist_templates(id) ON DELETE CASCADE;


--
-- Name: checklist_template_subitems checklist_template_subitems_template_item_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_template_subitems
    ADD CONSTRAINT checklist_template_subitems_template_item_id_fkey FOREIGN KEY (template_item_id) REFERENCES public.checklist_template_items(id) ON DELETE CASCADE;


--
-- Name: checklist_templates checklist_templates_section_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_templates
    ADD CONSTRAINT checklist_templates_section_id_fkey FOREIGN KEY (section_id) REFERENCES public.sections(id);


--
-- Name: department_sections department_sections_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.department_sections
    ADD CONSTRAINT department_sections_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.department(id);


--
-- Name: department_sections department_sections_section_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.department_sections
    ADD CONSTRAINT department_sections_section_id_fkey FOREIGN KEY (section_id) REFERENCES public.sections(id);


--
-- Name: checklist_instance_items fk_instance_items_completed_by; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instance_items
    ADD CONSTRAINT fk_instance_items_completed_by FOREIGN KEY (completed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: checklist_instances fk_instances_closed_by; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instances
    ADD CONSTRAINT fk_instances_closed_by FOREIGN KEY (closed_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: checklist_instances fk_instances_created_by; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_instances
    ADD CONSTRAINT fk_instances_created_by FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: checklist_templates fk_templates_created_by; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.checklist_templates
    ADD CONSTRAINT fk_templates_created_by FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: users fk_users_created_by; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT fk_users_created_by FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: gamification_scores gamification_scores_shift_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.gamification_scores
    ADD CONSTRAINT gamification_scores_shift_instance_id_fkey FOREIGN KEY (shift_instance_id) REFERENCES public.checklist_instances(id) ON DELETE CASCADE;


--
-- Name: gamification_scores gamification_scores_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.gamification_scores
    ADD CONSTRAINT gamification_scores_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: handover_notes handover_notes_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.handover_notes
    ADD CONSTRAINT handover_notes_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: handover_notes handover_notes_from_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.handover_notes
    ADD CONSTRAINT handover_notes_from_instance_id_fkey FOREIGN KEY (from_instance_id) REFERENCES public.checklist_instances(id);


--
-- Name: handover_notes handover_notes_to_instance_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.handover_notes
    ADD CONSTRAINT handover_notes_to_instance_id_fkey FOREIGN KEY (to_instance_id) REFERENCES public.checklist_instances(id);


--
-- Name: role_permissions role_permissions_permission_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_permission_id_fkey FOREIGN KEY (permission_id) REFERENCES public.permissions(id) ON DELETE RESTRICT;


--
-- Name: role_permissions role_permissions_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE RESTRICT;


--
-- Name: scheduled_shifts scheduled_shifts_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id);


--
-- Name: scheduled_shifts scheduled_shifts_assignment_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_assignment_id_fkey FOREIGN KEY (assignment_id) REFERENCES public.user_shift_assignments(id);


--
-- Name: scheduled_shifts scheduled_shifts_pattern_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_pattern_id_fkey FOREIGN KEY (pattern_id) REFERENCES public.shift_patterns(id);


--
-- Name: scheduled_shifts scheduled_shifts_shift_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_shift_id_fkey FOREIGN KEY (shift_id) REFERENCES public.shifts(id) ON DELETE CASCADE;


--
-- Name: scheduled_shifts scheduled_shifts_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.scheduled_shifts
    ADD CONSTRAINT scheduled_shifts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: shift_exceptions shift_exceptions_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_exceptions
    ADD CONSTRAINT shift_exceptions_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: shift_exceptions shift_exceptions_shift_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_exceptions
    ADD CONSTRAINT shift_exceptions_shift_id_fkey FOREIGN KEY (shift_id) REFERENCES public.shifts(id) ON DELETE SET NULL;


--
-- Name: shift_exceptions shift_exceptions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_exceptions
    ADD CONSTRAINT shift_exceptions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: shift_pattern_days shift_pattern_days_pattern_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_pattern_days
    ADD CONSTRAINT shift_pattern_days_pattern_id_fkey FOREIGN KEY (pattern_id) REFERENCES public.shift_patterns(id) ON DELETE CASCADE;


--
-- Name: shift_pattern_days shift_pattern_days_shift_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_pattern_days
    ADD CONSTRAINT shift_pattern_days_shift_id_fkey FOREIGN KEY (shift_id) REFERENCES public.shifts(id) ON DELETE SET NULL;


--
-- Name: shift_patterns shift_patterns_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_patterns
    ADD CONSTRAINT shift_patterns_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: shift_patterns shift_patterns_section_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.shift_patterns
    ADD CONSTRAINT shift_patterns_section_id_fkey FOREIGN KEY (section_id) REFERENCES public.sections(id) ON DELETE CASCADE;


--
-- Name: user_days_off user_days_off_approved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_days_off
    ADD CONSTRAINT user_days_off_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.users(id);


--
-- Name: user_days_off user_days_off_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_days_off
    ADD CONSTRAINT user_days_off_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_departments user_departments_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_departments
    ADD CONSTRAINT user_departments_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.department(id);


--
-- Name: user_departments user_departments_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_departments
    ADD CONSTRAINT user_departments_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: user_operational_streaks user_operational_streaks_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_operational_streaks
    ADD CONSTRAINT user_operational_streaks_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_roles user_roles_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(id) ON DELETE RESTRICT;


--
-- Name: user_roles user_roles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE RESTRICT;


--
-- Name: user_shift_assignments user_shift_assignments_assigned_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_shift_assignments
    ADD CONSTRAINT user_shift_assignments_assigned_by_fkey FOREIGN KEY (assigned_by) REFERENCES public.users(id);


--
-- Name: user_shift_assignments user_shift_assignments_shift_pattern_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_shift_assignments
    ADD CONSTRAINT user_shift_assignments_shift_pattern_id_fkey FOREIGN KEY (shift_pattern_id) REFERENCES public.shift_patterns(id) ON DELETE SET NULL;


--
-- Name: user_shift_assignments user_shift_assignments_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.user_shift_assignments
    ADD CONSTRAINT user_shift_assignments_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: users users_department_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_department_id_fkey FOREIGN KEY (department_id) REFERENCES public.department(id);


--
-- Name: users users_section_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_section_id_fkey FOREIGN KEY (section_id) REFERENCES public.sections(id);


--
-- PostgreSQL database dump complete
--

\unrestrict 7aFs54F46O2qM11n8D24ox0mRXibpVnBHJ0rZ0sKTE9Czmb6w134tqyhDDnQthp

