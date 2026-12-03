-- =============================================================================
-- Smart Patient Intake, Triage Routing & Appointment Operations Automation
-- PostgreSQL Database Schema (PostgreSQL 16+)
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- -----------------------------------------------------------------------------
-- 1. Helper Trigger Function for Automatic updated_at Timestamps
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- -----------------------------------------------------------------------------
-- 2. Hospital Departments Catalog
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS departments (
    id                  SERIAL PRIMARY KEY,
    code                VARCHAR(30) NOT NULL UNIQUE,
    name                VARCHAR(100) NOT NULL,
    triage_phone        VARCHAR(30),
    default_sla_minutes INTEGER NOT NULL DEFAULT 60 CHECK (default_sla_minutes > 0),
    is_active           BOOLEAN NOT NULL DEFAULT TRUE,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO departments (code, name, triage_phone, default_sla_minutes)
VALUES
    ('EMERGENCY',        'Emergency & Trauma Care',       'ext-100', 5),
    ('CARDIOLOGY',       'Cardiology & Vascular Unit',    'ext-210', 15),
    ('NEUROLOGY',        'Neurology & Stroke Center',     'ext-220', 15),
    ('ORTHOPEDICS',      'Orthopedics & Fracture Clinic', 'ext-230', 45),
    ('PEDIATRICS',       'Pediatrics & Child Care',       'ext-240', 30),
    ('OB_GYN',           'Obstetrics & Gynecology',       'ext-250', 30),
    ('DERMATOLOGY',      'Dermatology Outpatient',        'ext-260', 120),
    ('DIAGNOSTICS',      'Diagnostic Imaging & Lab',      'ext-270', 60),
    ('GENERAL_MEDICINE', 'General & Internal Medicine',   'ext-200', 60)
ON CONFLICT (code) DO NOTHING;

-- -----------------------------------------------------------------------------
-- 3. Patients Table
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS patients (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    full_name           VARCHAR(150) NOT NULL,
    date_of_birth       DATE NOT NULL,
    gender              VARCHAR(30) DEFAULT 'Unspecified',
    phone               VARCHAR(30) NOT NULL,
    email               VARCHAR(150),
    preferred_language  VARCHAR(40) NOT NULL DEFAULT 'English',
    insurance_provider  VARCHAR(120),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_patients_phone ON patients (phone);
CREATE INDEX IF NOT EXISTS idx_patients_email ON patients (email);
CREATE INDEX IF NOT EXISTS idx_patients_dedup_lookup
    ON patients (lower(trim(full_name)), date_of_birth, regexp_replace(phone, '\D', '', 'g'));

DROP TRIGGER IF EXISTS trg_patients_updated_at ON patients;
CREATE TRIGGER trg_patients_updated_at
    BEFORE UPDATE ON patients
    FOR EACH ROW
    EXECUTE FUNCTION set_updated_at();

-- -----------------------------------------------------------------------------
-- 4. Triage Requests & Routing Queue
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS triage_requests (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    reference_code          VARCHAR(32) NOT NULL UNIQUE,
    patient_id              UUID NOT NULL REFERENCES patients(id) ON DELETE CASCADE,
    enquiry_type            VARCHAR(40) NOT NULL CHECK (
                                enquiry_type IN (
                                    'emergency',
                                    'new_appointment',
                                    'follow_up',
                                    'specialist_referral',
                                    'diagnostic_lab',
                                    'general_enquiry'
                                )
                            ),
    chief_complaint         TEXT NOT NULL,
    symptoms                TEXT[] NOT NULL DEFAULT '{}',
    pain_level              INTEGER NOT NULL DEFAULT 0 CHECK (pain_level BETWEEN 0 AND 10),
    red_flags               TEXT[] NOT NULL DEFAULT '{}',
    triage_level            VARCHAR(20) NOT NULL CHECK (
                                triage_level IN ('CRITICAL', 'URGENT', 'SEMI_URGENT', 'ROUTINE')
                            ),
    triage_score            INTEGER NOT NULL DEFAULT 0,
    routed_department_id    INTEGER REFERENCES departments(id),
    routed_department_code  VARCHAR(30) NOT NULL,
    validation_status       VARCHAR(20) NOT NULL DEFAULT 'VALIDATED' CHECK (
                                validation_status IN ('VALIDATED', 'NEEDS_REVIEW', 'REJECTED')
                            ),
    status                  VARCHAR(30) NOT NULL DEFAULT 'NEW' CHECK (
                                status IN (
                                    'NEW',
                                    'ACKNOWLEDGED',
                                    'SCHEDULED',
                                    'IN_PROGRESS',
                                    'COMPLETED',
                                    'CANCELLED'
                                )
                            ),
    preferred_date          DATE,
    preferred_time_slot     VARCHAR(40),
    acknowledgement_sent    BOOLEAN NOT NULL DEFAULT FALSE,
    acknowledged_at         TIMESTAMPTZ,
    follow_up_required      BOOLEAN NOT NULL DEFAULT FALSE,
    follow_up_due_at        TIMESTAMPTZ,
    admin_notes             TEXT,
    source_channel          VARCHAR(30) NOT NULL DEFAULT 'web_portal',
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_triage_requests_status ON triage_requests (status);
CREATE INDEX IF NOT EXISTS idx_triage_requests_level ON triage_requests (triage_level);
CREATE INDEX IF NOT EXISTS idx_triage_requests_dept ON triage_requests (routed_department_code);
CREATE INDEX IF NOT EXISTS idx_triage_requests_follow_up
    ON triage_requests (follow_up_required, follow_up_due_at)
    WHERE follow_up_required = TRUE;
CREATE INDEX IF NOT EXISTS idx_triage_requests_dedup_lookup
    ON triage_requests (patient_id, enquiry_type, created_at DESC)
    WHERE status IN ('NEW', 'ACKNOWLEDGED', 'IN_PROGRESS', 'SCHEDULED');
CREATE INDEX IF NOT EXISTS idx_triage_requests_created_at ON triage_requests (created_at DESC);

DROP TRIGGER IF EXISTS trg_triage_requests_updated_at ON triage_requests;
CREATE TRIGGER trg_triage_requests_updated_at
    BEFORE UPDATE ON triage_requests
    FOR EACH ROW
    EXECUTE FUNCTION set_updated_at();

-- -----------------------------------------------------------------------------
-- 5. Appointments Table
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS appointments (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    triage_request_id       UUID NOT NULL UNIQUE REFERENCES triage_requests(id) ON DELETE CASCADE,
    patient_id              UUID NOT NULL REFERENCES patients(id) ON DELETE CASCADE,
    department_id           INTEGER REFERENCES departments(id),
    assigned_clinician      VARCHAR(120),
    scheduled_start         TIMESTAMPTZ,
    scheduled_end           TIMESTAMPTZ,
    appointment_status      VARCHAR(30) NOT NULL DEFAULT 'PENDING_CONFIRMATION' CHECK (
                                appointment_status IN (
                                    'PENDING_CONFIRMATION',
                                    'CONFIRMED',
                                    'RESCHEDULED',
                                    'COMPLETED',
                                    'CANCELLED',
                                    'NO_SHOW'
                                )
                            ),
    confirmation_channel    VARCHAR(30) NOT NULL DEFAULT 'email',
    notes                   TEXT,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_appointments_status ON appointments (appointment_status);
CREATE INDEX IF NOT EXISTS idx_appointments_start ON appointments (scheduled_start);

DROP TRIGGER IF EXISTS trg_appointments_updated_at ON appointments;
CREATE TRIGGER trg_appointments_updated_at
    BEFORE UPDATE ON appointments
    FOR EACH ROW
    EXECUTE FUNCTION set_updated_at();

-- -----------------------------------------------------------------------------
-- 6. Audit & Automation Event Logs
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS audit_logs (
    id                  BIGSERIAL PRIMARY KEY,
    triage_request_id   UUID REFERENCES triage_requests(id) ON DELETE CASCADE,
    event_type          VARCHAR(50) NOT NULL,
    actor               VARCHAR(80) NOT NULL DEFAULT 'n8n_workflow',
    details             JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_request ON audit_logs (triage_request_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_event ON audit_logs (event_type);

-- -----------------------------------------------------------------------------
-- 7. Operational Queue View for Admin Dashboard & n8n
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_triage_operations_queue AS
SELECT
    tr.id,
    tr.reference_code,
    p.id AS patient_id,
    p.full_name,
    p.date_of_birth,
    p.gender,
    p.phone,
    p.email,
    p.preferred_language,
    p.insurance_provider,
    tr.enquiry_type,
    tr.chief_complaint,
    tr.symptoms,
    tr.pain_level,
    tr.red_flags,
    tr.triage_level,
    tr.triage_score,
    tr.routed_department_code,
    d.name AS routed_department_name,
    d.default_sla_minutes,
    tr.validation_status,
    tr.status,
    tr.preferred_date,
    tr.preferred_time_slot,
    tr.acknowledgement_sent,
    tr.acknowledged_at,
    tr.follow_up_required,
    tr.follow_up_due_at,
    tr.admin_notes,
    a.assigned_clinician,
    a.scheduled_start,
    a.appointment_status,
    tr.created_at,
    tr.updated_at
FROM triage_requests tr
JOIN patients p ON p.id = tr.patient_id
LEFT JOIN departments d ON d.id = tr.routed_department_id
LEFT JOIN appointments a ON a.triage_request_id = tr.id
ORDER BY
    CASE tr.triage_level
        WHEN 'CRITICAL' THEN 1
        WHEN 'URGENT' THEN 2
        WHEN 'SEMI_URGENT' THEN 3
        ELSE 4
    END,
    tr.created_at DESC;

-- -----------------------------------------------------------------------------
-- 8. Reference Sequence & Concurrency-Safe Intake/Deduplication Function
-- -----------------------------------------------------------------------------
CREATE SEQUENCE IF NOT EXISTS hosp_ref_seq START WITH 10001 INCREMENT BY 1;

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
