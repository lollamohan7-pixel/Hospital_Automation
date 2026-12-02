(function () {
  const STORAGE_KEY_CASES = "hospital_automation_cases";
  const STORAGE_KEY_WEBHOOK = "hospital_automation_webhook_url";
  const DEFAULT_WEBHOOK_BASE = "http://localhost:5678/webhook";

  const form = document.getElementById("intakeForm");
  const ackCard = document.getElementById("acknowledgementCard");
  const errorSummary = document.getElementById("formErrorSummary");
  const webhookInput = document.getElementById("webhookBaseUrl");
  const saveWebhookBtn = document.getElementById("saveWebhookBtn");
  const connectionBadge = document.getElementById("connectionBadge");
  const painSlider = document.getElementById("painLevel");
  const painPill = document.getElementById("painValuePill");
  const submitBtn = document.getElementById("submitBtn");
  const newIntakeBtn = document.getElementById("newIntakeBtn");

  // Resolve dashboard link for both Docker Nginx (/dashboard/dashboard.html) and local file/Live Server (../dashboard/dashboard.html)
  function resolveDashboardHref() {
    const isLocalFolder =
      window.location.protocol === "file:" ||
      window.location.pathname.includes("/frontend/");
    return isLocalFolder ? "../dashboard/dashboard.html" : "/dashboard/dashboard.html";
  }

  const dashHref = resolveDashboardHref();
  const dashNavLink = document.getElementById("dashboardNavLink");
  const ackDashLink = document.getElementById("ackDashboardLink");
  if (dashNavLink) dashNavLink.setAttribute("href", dashHref);
  if (ackDashLink) ackDashLink.setAttribute("href", dashHref);

  // Initialize webhook URL from localStorage
  const savedWebhook = localStorage.getItem(STORAGE_KEY_WEBHOOK);
  if (savedWebhook) {
    webhookInput.value = savedWebhook;
  }

  // Default minimum preferred date to today
  const preferredDateInput = document.getElementById("preferredDate");
  if (preferredDateInput) {
    preferredDateInput.min = new Date().toISOString().split("T")[0];
  }

  saveWebhookBtn.addEventListener("click", () => {
    const cleaned = webhookInput.value.trim().replace(/\/+$/, "") || DEFAULT_WEBHOOK_BASE;
    webhookInput.value = cleaned;
    localStorage.setItem(STORAGE_KEY_WEBHOOK, cleaned);
    setConnectionBadge("URL Saved", "badge-ROUTINE");
  });

  function setConnectionBadge(text, badgeClass) {
    connectionBadge.textContent = text;
    connectionBadge.className = `badge ${badgeClass}`;
  }

  function getSelectedSymptoms() {
    return Array.from(document.querySelectorAll('input[name="symptoms"]:checked')).map(
      (el) => el.value
    );
  }

  // Mirrors the exact scoring and routing logic in workflows/patient_intake.json
  function evaluateTriagePreview(payload) {
    const complaintLower = (payload.chief_complaint || "").toLowerCase();
    const symptomSet = new Set((payload.symptoms || []).map((s) => s.toLowerCase()));
    const painLevel = Number(payload.pain_level) || 0;
    const enquiryType = payload.enquiry_type || "new_appointment";

    const redFlags = [];
    if (symptomSet.has("chest_pain") || /chest pain|heart|angina|palpitation/.test(complaintLower)) {
      redFlags.push("chest_pain");
    }
    if (
      symptomSet.has("shortness_of_breath") ||
      /shortness of breath|difficulty breathing|can't breathe|wheezing/.test(complaintLower)
    ) {
      redFlags.push("shortness_of_breath");
    }
    if (symptomSet.has("severe_bleeding") || /bleeding|hemorrhage|blood loss/.test(complaintLower)) {
      redFlags.push("severe_bleeding");
    }
    if (
      symptomSet.has("dizziness_fainting") ||
      /faint|unconscious|stroke|slurred speech|numbness/.test(complaintLower)
    ) {
      redFlags.push("neurological_red_flag");
    }

    let triageScore = painLevel * 5;
    if (enquiryType === "emergency") triageScore += 45;
    triageScore += redFlags.length * 25;
    triageScore += symptomSet.size * 4;

    let triageLevel = "ROUTINE";
    let slaMinutes = 120;
    if (
      enquiryType === "emergency" ||
      redFlags.length >= 2 ||
      (redFlags.includes("chest_pain") && painLevel >= 7) ||
      painLevel >= 9
    ) {
      triageLevel = "CRITICAL";
      slaMinutes = 5;
    } else if (
      redFlags.length === 1 ||
      painLevel >= 6 ||
      symptomSet.has("high_fever") ||
      symptomSet.has("fracture_trauma")
    ) {
      triageLevel = "URGENT";
      slaMinutes = 15;
    } else if (
      painLevel >= 3 ||
      enquiryType === "follow_up" ||
      enquiryType === "specialist_referral"
    ) {
      triageLevel = "SEMI_URGENT";
      slaMinutes = 45;
    }

    let deptCode = "GENERAL_MEDICINE";
    let deptName = "General & Internal Medicine";
    if (triageLevel === "CRITICAL") {
      deptCode = "EMERGENCY";
      deptName = "Emergency & Trauma Care";
    } else if (symptomSet.has("chest_pain") || /cardio|heart|blood pressure/.test(complaintLower)) {
      deptCode = "CARDIOLOGY";
      deptName = "Cardiology & Vascular Unit";
    } else if (
      symptomSet.has("neurological_headache") ||
      symptomSet.has("dizziness_fainting") ||
      /migraine|seizure|stroke|dizzy|nerve/.test(complaintLower)
    ) {
      deptCode = "NEUROLOGY";
      deptName = "Neurology & Stroke Center";
    } else if (
      symptomSet.has("fracture_trauma") ||
      /fracture|sprain|joint|knee|back pain|bone/.test(complaintLower)
    ) {
      deptCode = "ORTHOPEDICS";
      deptName = "Orthopedics & Fracture Clinic";
    } else if (
      symptomSet.has("pediatric_concern") ||
      /child|infant|pediatric|baby/.test(complaintLower)
    ) {
      deptCode = "PEDIATRICS";
      deptName = "Pediatrics & Child Care";
    } else if (/pregnan|gyne|obstetric|maternity/.test(complaintLower)) {
      deptCode = "OB_GYN";
      deptName = "Obstetrics & Gynecology";
    } else if (
      symptomSet.has("skin_rash") ||
      /rash|skin|eczema|allergy/.test(complaintLower)
    ) {
      deptCode = "DERMATOLOGY";
      deptName = "Dermatology Outpatient";
    } else if (
      enquiryType === "diagnostic_lab" ||
      /lab|blood test|x-ray|mri|ct scan|ultrasound/.test(complaintLower)
    ) {
      deptCode = "DIAGNOSTICS";
      deptName = "Diagnostic Imaging & Lab";
    }

    const followUpRequired =
      triageLevel === "CRITICAL" || triageLevel === "URGENT" || enquiryType === "follow_up";

    return {
      red_flags: redFlags,
      triage_level: triageLevel,
      triage_score: triageScore,
      routed_department_code: deptCode,
      routed_department_name: deptName,
      sla_minutes: slaMinutes,
      follow_up_required: followUpRequired,
    };
  }

  function updateLivePreview() {
    const painVal = Number(painSlider.value);
    painPill.textContent = `${painVal} / 10`;

    const assessment = evaluateTriagePreview({
      enquiry_type: document.getElementById("enquiryType").value,
      chief_complaint: document.getElementById("chiefComplaint").value,
      symptoms: getSelectedSymptoms(),
      pain_level: painVal,
    });

    const priorityEl = document.getElementById("previewPriority");
    priorityEl.textContent = assessment.triage_level;
    priorityEl.className = `badge badge-${assessment.triage_level}`;
    document.getElementById("previewDepartment").textContent = assessment.routed_department_name;
    document.getElementById("previewSla").textContent = `${assessment.sla_minutes} mins`;
    document.getElementById("previewScore").textContent = `${assessment.triage_score} pts`;
    document.getElementById("previewFollowUp").textContent = assessment.follow_up_required
      ? "Priority SLA Follow-Up"
      : "Standard Queue";
  }

  form.addEventListener("input", updateLivePreview);
  form.addEventListener("change", updateLivePreview);
  updateLivePreview();

  function clearErrors() {
    errorSummary.classList.add("hidden");
    errorSummary.innerHTML = "";
    document.querySelectorAll("[data-error-for]").forEach((el) => {
      el.textContent = "";
    });
  }

  function setFieldError(fieldId, message) {
    const el = document.querySelector(`[data-error-for="${fieldId}"]`);
    if (el) el.textContent = message;
  }

  function validateForm() {
    clearErrors();
    const errors = [];

    const fullName = document.getElementById("fullName").value.trim();
    const dob = document.getElementById("dob").value.trim();
    const phone = document.getElementById("phone").value.trim();
    const email = document.getElementById("email").value.trim();
    const chiefComplaint = document.getElementById("chiefComplaint").value.trim();
    const consent = document.getElementById("consentCheck").checked;

    if (fullName.length < 2) {
      setFieldError("fullName", "Enter at least 2 characters.");
      errors.push("Patient full name is required.");
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(dob)) {
      setFieldError("dob", "Select a valid date of birth.");
      errors.push("Date of birth is required.");
    } else if (new Date(dob) > new Date()) {
      setFieldError("dob", "Date of birth cannot be in the future.");
      errors.push("Date of birth cannot be in the future.");
    }
    if (phone.replace(/[^0-9+]/g, "").length < 7) {
      setFieldError("phone", "Enter a valid phone number (at least 7 digits).");
      errors.push("Valid phone number is required.");
    }
    if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      setFieldError("email", "Enter a valid email address.");
      errors.push("Email format is invalid.");
    }
    if (chiefComplaint.length < 5) {
      setFieldError("chiefComplaint", "Please enter at least 5 characters describing the issue.");
      errors.push("Chief complaint must be at least 5 characters.");
    }
    if (!consent) {
      setFieldError("consentCheck", "Consent is required to submit.");
      errors.push("Please confirm patient consent before submitting.");
    }

    if (errors.length > 0) {
      errorSummary.innerHTML = `<strong>Please fix the following:</strong><ul style="margin:6px 0 0;padding-left:18px;">${errors
        .map((e) => `<li>${e}</li>`)
        .join("")}</ul>`;
      errorSummary.classList.remove("hidden");
      return false;
    }
    return true;
  }

  function saveCaseToLocalStore(record) {
    const existing = JSON.parse(localStorage.getItem(STORAGE_KEY_CASES) || "[]");
    existing.unshift(record);
    localStorage.setItem(STORAGE_KEY_CASES, JSON.stringify(existing));
  }

  function buildLocalResult(payload) {
    const assessment = evaluateTriagePreview(payload);
    const now = new Date();
    const rand = Math.floor(1000 + Math.random() * 9000);
    const referenceCode = `HOSP-${now.getFullYear()}-${String(now.getMonth() + 1).padStart(
      2,
      "0"
    )}${String(now.getDate()).padStart(2, "0")}-${rand}`;
    const followUpDueAt = assessment.follow_up_required
      ? new Date(now.getTime() + assessment.sla_minutes * 60000).toISOString()
      : null;

    const acknowledgementMessage =
      assessment.triage_level === "CRITICAL"
        ? `IMMEDIATE PRIORITY (${referenceCode}): Routed to ${assessment.routed_department_name}. Clinical triage team alerted for < ${assessment.sla_minutes} min response.`
        : `Request ${referenceCode} validated and routed to ${assessment.routed_department_name} (${assessment.triage_level}). Expected triage follow-up within ${assessment.sla_minutes} minutes.`;

    return {
      reference_code: referenceCode,
      ...payload,
      ...assessment,
      status: "ACKNOWLEDGED",
      acknowledgement_sent: true,
      follow_up_due_at: followUpDueAt,
      acknowledgement_message: acknowledgementMessage,
      assigned_clinician: "",
      admin_notes: "",
      created_at: now.toISOString(),
    };
  }

  function showAcknowledgement(result, deliveryMode) {
    document.getElementById("ackSummaryText").textContent = result.acknowledgement_message;
    document.getElementById("ackRefCode").textContent = result.reference_code;
    const badgeEl = document.getElementById("ackPriorityBadge");
    badgeEl.innerHTML = `<span class="badge badge-${result.triage_level}">${result.triage_level}</span>`;
    document.getElementById("ackDepartment").textContent =
      result.routed_department_name || result.routed_department_code;
    document.getElementById("ackSla").textContent = `${result.sla_minutes} minutes`;
    document.getElementById("ackDeliveryMode").textContent = deliveryMode;
    document.getElementById("ackStatus").textContent = result.status || "ACKNOWLEDGED";

    form.classList.add("hidden");
    ackCard.classList.remove("hidden");
    ackCard.scrollIntoView({ behavior: "smooth", block: "start" });
  }

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!validateForm()) return;

    const payload = {
      full_name: document.getElementById("fullName").value.trim(),
      date_of_birth: document.getElementById("dob").value.trim(),
      gender: document.getElementById("gender").value,
      phone: document.getElementById("phone").value.trim(),
      email: document.getElementById("email").value.trim(),
      preferred_language: document.getElementById("preferredLanguage").value,
      insurance_provider: document.getElementById("insuranceProvider").value.trim(),
      enquiry_type: document.getElementById("enquiryType").value,
      chief_complaint: document.getElementById("chiefComplaint").value.trim(),
      symptoms: getSelectedSymptoms(),
      pain_level: Number(painSlider.value),
      preferred_date: document.getElementById("preferredDate").value,
      preferred_time_slot: document.getElementById("preferredTimeSlot").value,
    };

    const webhookBase =
      (webhookInput.value.trim() || DEFAULT_WEBHOOK_BASE).replace(/\/+$/, "");
    submitBtn.disabled = true;
    submitBtn.textContent = "Routing Enquiry...";

    try {
      const response = await fetch(`${webhookBase}/patient-intake`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });

      const data = await response.json();
      if (!response.ok || !data.success) {
        throw new Error((data.errors && data.errors.join(" ")) || "n8n validation failed");
      }

      setConnectionBadge("n8n Live Connected", "badge-ROUTINE");
      const localRecord = {
        ...buildLocalResult(payload),
        ...data,
      };
      saveCaseToLocalStore(localRecord);
      showAcknowledgement(data, "Live n8n + PostgreSQL");
    } catch (_err) {
      // Graceful local fallback when Docker/n8n is not running yet
      setConnectionBadge("Local Fallback Mode", "badge-SEMI_URGENT");
      const fallbackResult = buildLocalResult(payload);
      saveCaseToLocalStore(fallbackResult);
      showAcknowledgement(fallbackResult, "Local Browser Queue (n8n offline)");
    } finally {
      submitBtn.disabled = false;
      submitBtn.textContent = "Submit & Run Triage Routing";
    }
  });

  newIntakeBtn.addEventListener("click", () => {
    form.reset();
    clearErrors();
    updateLivePreview();
    ackCard.classList.add("hidden");
    form.classList.remove("hidden");
  });

  document.getElementById("resetBtn").addEventListener("click", () => {
    setTimeout(() => {
      clearErrors();
      updateLivePreview();
    }, 0);
  });
})();
