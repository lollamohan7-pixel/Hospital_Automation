-- =============================================================================
-- Safe Non-Destructive Migration 001:
-- Adds reference sequence, deduplication lookup indexes, and concurrency-safe
-- PL/pgSQL intake function fn_process_patient_intake() without altering or
-- deleting any existing patient, triage, appointment, or audit data.
-- =============================================================================

CREATE SEQUENCE IF NOT EXISTS hosp_ref_seq START WITH 10001 INCREMENT BY 1;

CREATE INDEX IF NOT EXISTS idx_patients_dedup_lookup
    ON patients (lower(trim(full_name)), date_of_birth, regexp_replace(phone, '\D', '', 'g'));

CREATE INDEX IF NOT EXISTS idx_triage_requests_dedup_lookup
    ON triage_requests (patient_id, enquiry_type, created_at DESC)
    WHERE status IN ('NEW', 'ACKNOWLEDGED', 'IN_PROGRESS', 'SCHEDULED');

DROP FUNCTION IF EXISTS fn_process_patient_intake(
    TEXT, DATE, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT,
    TEXT[], INTEGER, TEXT[], TEXT, TEXT, INTEGER, DATE, TEXT,
    BOOLEAN, TIMESTAMPTZ, TEXT
);

DROP FUNCTION IF EXISTS fn_process_patient_intake(
    TEXT, DATE, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT,
    TEXT[], INTEGER, TEXT[], TEXT, TEXT, INTEGER, DATE, TEXT,
    BOOLEAN, TIMESTAMPTZ, TEXT, TEXT
);

CREATE OR REPLACE FUNCTION fn_process_patient_intake(
    p_full_name TEXT,
    p_dob DATE,
    p_gender TEXT,
    p_phone TEXT,
    p_email TEXT,
    p_preferred_language TEXT,
    p_insurance_provider TEXT,
    p_reference_code TEXT,
    p_enquiry_type TEXT,
    p_chief_complaint TEXT,
    p_symptoms TEXT[],
    p_pain_level INTEGER,
    p_red_flags TEXT[],
    p_routed_department_code TEXT,
    p_triage_level TEXT,
    p_triage_score INTEGER,
    p_preferred_date DATE,
    p_preferred_time_slot TEXT,
    p_follow_up_required BOOLEAN,
    p_follow_up_due_at TIMESTAMPTZ,
    p_source_channel TEXT DEFAULT 'web_portal',
    p_validation_status TEXT DEFAULT 'VALIDATED'
)
RETURNS TABLE (
    id UUID,
    reference_code VARCHAR(32),
    patient_id UUID,
    routed_department_id INTEGER,
    routed_department_code VARCHAR(30),
    routed_department_name VARCHAR(100),
    sla_minutes INTEGER,
    triage_level VARCHAR(20),
    triage_score INTEGER,
    validation_status VARCHAR(20),
    status VARCHAR(30),
    created_at TIMESTAMPTZ,
    duplicate BOOLEAN,
    patient_created BOOLEAN
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_norm_name TEXT := lower(trim(COALESCE(p_full_name, '')));
    v_norm_phone TEXT := regexp_replace(COALESCE(p_phone, ''), '\D', '', 'g');
    v_norm_complaint TEXT := regexp_replace(lower(trim(COALESCE(p_chief_complaint, ''))), '\s+', ' ', 'g');
    v_validation_status VARCHAR(20) := CASE
        WHEN p_validation_status IN ('VALIDATED', 'NEEDS_REVIEW', 'REJECTED') THEN p_validation_status
        ELSE 'VALIDATED'
    END;
    v_patient_id UUID;
    v_patient_created BOOLEAN := FALSE;
    v_dept_id INTEGER;
    v_dept_code VARCHAR(30);
    v_dept_name VARCHAR(100);
    v_sla_minutes INTEGER := 60;
    v_existing RECORD;
    v_ref_code VARCHAR(32);
    v_new_req RECORD;
BEGIN
    PERFORM pg_advisory_xact_lock(
        hashtextextended(v_norm_name || '|' || p_dob::text || '|' || v_norm_phone, 0)
    );

    SELECT p.id
    INTO v_patient_id
    FROM patients p
    WHERE lower(trim(p.full_name)) = v_norm_name
      AND p.date_of_birth = p_dob
      AND regexp_replace(p.phone, '\D', '', 'g') = v_norm_phone
    ORDER BY p.created_at ASC, p.id ASC
    LIMIT 1;

    IF v_patient_id IS NULL THEN
        INSERT INTO patients (
            full_name,
            date_of_birth,
            gender,
            phone,
            email,
            preferred_language,
            insurance_provider
        )
        VALUES (
            trim(p_full_name),
            p_dob,
            COALESCE(NULLIF(trim(p_gender), ''), 'Unspecified'),
            trim(p_phone),
            NULLIF(trim(COALESCE(p_email, '')), ''),
            COALESCE(NULLIF(trim(p_preferred_language), ''), 'English'),
            NULLIF(trim(COALESCE(p_insurance_provider, '')), '')
        )
        RETURNING patients.id INTO v_patient_id;
        v_patient_created := TRUE;
    ELSE
        UPDATE patients
        SET
            email = COALESCE(patients.email, NULLIF(trim(COALESCE(p_email, '')), '')),
            insurance_provider = COALESCE(patients.insurance_provider, NULLIF(trim(COALESCE(p_insurance_provider, '')), ''))
        WHERE patients.id = v_patient_id
          AND (
              (patients.email IS NULL AND NULLIF(trim(COALESCE(p_email, '')), '') IS NOT NULL)
              OR (patients.insurance_provider IS NULL AND NULLIF(trim(COALESCE(p_insurance_provider, '')), '') IS NOT NULL)
          );
    END IF;

    SELECT d.id, d.code, d.name, d.default_sla_minutes
    INTO v_dept_id, v_dept_code, v_dept_name, v_sla_minutes
    FROM departments d
    WHERE d.code = COALESCE(NULLIF(trim(p_routed_department_code), ''), 'GENERAL_MEDICINE')
    LIMIT 1;

    IF v_dept_id IS NULL THEN
        SELECT d.id, d.code, d.name, d.default_sla_minutes
        INTO v_dept_id, v_dept_code, v_dept_name, v_sla_minutes
        FROM departments d
        WHERE d.code = 'GENERAL_MEDICINE'
        LIMIT 1;
    END IF;

    SELECT
        tr.id,
        tr.reference_code,
        tr.patient_id,
        tr.routed_department_id,
        tr.routed_department_code,
        COALESCE(d.name, tr.routed_department_code)::VARCHAR(100) AS dept_name,
        COALESCE(d.default_sla_minutes, v_sla_minutes) AS sla_mins,
        tr.triage_level,
        tr.triage_score,
        tr.validation_status,
        tr.status,
        tr.created_at
    INTO v_existing
    FROM triage_requests tr
    LEFT JOIN departments d ON d.id = tr.routed_department_id
    WHERE tr.patient_id = v_patient_id
      AND tr.enquiry_type = p_enquiry_type
      AND regexp_replace(lower(trim(tr.chief_complaint)), '\s+', ' ', 'g') = v_norm_complaint
      AND tr.created_at >= NOW() - INTERVAL '24 hours'
      AND tr.status IN ('NEW', 'ACKNOWLEDGED', 'IN_PROGRESS', 'SCHEDULED')
    ORDER BY tr.created_at DESC
    LIMIT 1;

    IF FOUND THEN
        INSERT INTO audit_logs (triage_request_id, event_type, actor, details)
        VALUES (
            v_existing.id,
            'DUPLICATE_INTAKE_SUPPRESSED',
            'n8n_patient_intake_workflow',
            jsonb_build_object(
                'reference_code', v_existing.reference_code,
                'patient_id', v_patient_id,
                'enquiry_type', p_enquiry_type
            )
        );

        RETURN QUERY SELECT
            v_existing.id,
            v_existing.reference_code,
            v_existing.patient_id,
            v_existing.routed_department_id,
            v_existing.routed_department_code,
            v_existing.dept_name,
            v_existing.sla_mins,
            v_existing.triage_level,
            v_existing.triage_score,
            v_existing.validation_status,
            v_existing.status,
            v_existing.created_at,
            TRUE,
            v_patient_created;
        RETURN;
    END IF;

    v_ref_code := NULLIF(trim(COALESCE(p_reference_code, '')), '');
    IF v_ref_code IS NULL OR EXISTS (SELECT 1 FROM triage_requests tr WHERE tr.reference_code = v_ref_code) THEN
        v_ref_code := 'HOSP-' || to_char(NOW() AT TIME ZONE 'Asia/Kolkata', 'YYYYMMDD') || '-' || LPAD(nextval('hosp_ref_seq')::text, 5, '0');
    END IF;

    INSERT INTO triage_requests (
        reference_code,
        patient_id,
        enquiry_type,
        chief_complaint,
        symptoms,
        pain_level,
        red_flags,
        triage_level,
        triage_score,
        routed_department_id,
        routed_department_code,
        validation_status,
        status,
        preferred_date,
        preferred_time_slot,
        acknowledgement_sent,
        acknowledged_at,
        follow_up_required,
        follow_up_due_at,
        source_channel
    )
    VALUES (
        v_ref_code,
        v_patient_id,
        p_enquiry_type,
        trim(p_chief_complaint),
        COALESCE(p_symptoms, '{}'),
        COALESCE(p_pain_level, 0),
        COALESCE(p_red_flags, '{}'),
        p_triage_level,
        COALESCE(p_triage_score, 0),
        v_dept_id,
        COALESCE(v_dept_code, p_routed_department_code),
        v_validation_status,
        'ACKNOWLEDGED',
        p_preferred_date,
        NULLIF(trim(COALESCE(p_preferred_time_slot, '')), ''),
        TRUE,
        NOW(),
        COALESCE(p_follow_up_required, FALSE) OR v_validation_status = 'NEEDS_REVIEW',
        COALESCE(p_follow_up_due_at, CASE WHEN v_validation_status = 'NEEDS_REVIEW' THEN NOW() + INTERVAL '60 minutes' ELSE NULL END),
        COALESCE(NULLIF(trim(COALESCE(p_source_channel, '')), ''), 'web_portal')
    )
    RETURNING
        triage_requests.id,
        triage_requests.reference_code,
        triage_requests.patient_id,
        triage_requests.routed_department_id,
        triage_requests.routed_department_code,
        triage_requests.triage_level,
        triage_requests.triage_score,
        triage_requests.validation_status,
        triage_requests.status,
        triage_requests.created_at
    INTO v_new_req;

    IF p_enquiry_type IN ('new_appointment', 'follow_up', 'specialist_referral', 'diagnostic_lab') THEN
        INSERT INTO appointments (
            triage_request_id,
            patient_id,
            department_id,
            appointment_status,
            confirmation_channel,
            notes
        )
        VALUES (
            v_new_req.id,
            v_new_req.patient_id,
            v_new_req.routed_department_id,
            'PENDING_CONFIRMATION',
            CASE WHEN NULLIF(trim(COALESCE(p_email, '')), '') IS NOT NULL THEN 'email' ELSE 'phone' END,
            'Auto-created by n8n patient intake workflow'
        );
    END IF;

    INSERT INTO audit_logs (triage_request_id, event_type, actor, details)
    VALUES (
        v_new_req.id,
        CASE
            WHEN v_new_req.triage_level = 'CRITICAL' THEN 'CRITICAL_TRIAGE_ESCALATION'
            WHEN v_new_req.validation_status = 'NEEDS_REVIEW' THEN 'INTAKE_NEEDS_MANUAL_REVIEW'
            ELSE 'INTAKE_ACKNOWLEDGED'
        END,
        'n8n_patient_intake_workflow',
        jsonb_build_object(
            'reference_code', v_new_req.reference_code,
            'triage_level', v_new_req.triage_level,
            'validation_status', v_new_req.validation_status,
            'routed_department', v_new_req.routed_department_code,
            'patient_created', v_patient_created
        )
    );

    RETURN QUERY SELECT
        v_new_req.id,
        v_new_req.reference_code,
        v_new_req.patient_id,
        v_new_req.routed_department_id,
        v_new_req.routed_department_code,
        COALESCE(v_dept_name, v_new_req.routed_department_code)::VARCHAR(100),
        v_sla_minutes,
        v_new_req.triage_level,
        v_new_req.triage_score,
        v_new_req.validation_status,
        v_new_req.status,
        v_new_req.created_at,
        FALSE,
        v_patient_created;
END;
$$;
