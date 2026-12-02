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
