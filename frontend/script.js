(function () {
  const STORAGE_KEY_CASES = "hospital_automation_cases";
  const STORAGE_KEY_WEBHOOK = "hospital_automation_webhook_url";
  const DEFAULT_WEBHOOK_BASE = "https://n8n-production-39401c80.up.railway.app/webhook";
  const REQUEST_TIMEOUT_MS = 15000;

  async function fetchWithTimeout(url, options = {}, timeoutMs = REQUEST_TIMEOUT_MS) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      return await fetch(url, { ...options, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  const form = document.getElementById("intakeForm");
  const ackCard = document.getElementById("acknowledgementCard");
  const duplicateNoticeBanner = document.getElementById("duplicateNoticeBanner");
  const errorSummary = document.getElementById("formErrorSummary");
  const webhookInput = document.getElementById("webhookBaseUrl");
  const saveWebhookBtn = document.getElementById("saveWebhookBtn");
  const testWebhookBtn = document.getElementById("testWebhookBtn");
  const connectionBadge = document.getElementById("connectionBadge");
  const painSlider = document.getElementById("painLevel");
  const painPill = document.getElementById("painValuePill");
  const submitBtn = document.getElementById("submitBtn");
  const newIntakeBtn = document.getElementById("newIntakeBtn");

  function escapeHtml(value) {
    return String(value ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");
  }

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

  function isLocalHostOrigin() {
    return (
      window.location.protocol === "file:" ||
      window.location.hostname === "localhost" ||
      window.location.hostname === "127.0.0.1"
    );
  }

  function resolveInitialWebhookBase() {
    const params = new URLSearchParams(window.location.search);
    const queryWebhook = params.get("webhook");
    if (queryWebhook) {
      const cleaned = queryWebhook.trim().replace(/\/+$/, "");
      localStorage.setItem(STORAGE_KEY_WEBHOOK, cleaned);
      return cleaned;
    }

    const saved = localStorage.getItem(STORAGE_KEY_WEBHOOK);
    if (saved) {
      const isSavedLocal = /:\/\/(localhost|127\.0\.0\.1)(:|\/|$)/i.test(saved);
      if (!isSavedLocal || isLocalHostOrigin()) {
        return saved.replace(/\/+$/, "");
      }
      localStorage.removeItem(STORAGE_KEY_WEBHOOK);
    }
    return DEFAULT_WEBHOOK_BASE;
  }

  webhookInput.value = resolveInitialWebhookBase();

  function getTodayIST() {
    return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date());
  }

  function isRealDate(value) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
    const [year, month, day] = value.split("-").map(Number);
    const date = new Date(Date.UTC(year, month - 1, day));
    return (
      date.getUTCFullYear() === year &&
      date.getUTCMonth() === month - 1 &&
      date.getUTCDate() === day
    );
  }

  const preferredDateInput = document.getElementById("preferredDate");
  if (preferredDateInput) {
    preferredDateInput.min = getTodayIST();
  }

  saveWebhookBtn.addEventListener("click", () => {
    const cleaned = webhookInput.value.trim().replace(/\/+$/, "") || DEFAULT_WEBHOOK_BASE;
    webhookInput.value = cleaned;
    localStorage.setItem(STORAGE_KEY_WEBHOOK, cleaned);
    setConnectionBadge("URL Saved", "badge-ROUTINE");
  });

  async function checkEndpointHealth() {
    const webhookBase = (webhookInput.value.trim() || DEFAULT_WEBHOOK_BASE).replace(/\/+$/, "");
    setConnectionBadge("Testing...", "badge-neutral");
    if (testWebhookBtn) testWebhookBtn.disabled = true;
    try {
      const res = await fetchWithTimeout(`${webhookBase}/triage-dashboard`);
      if (res.ok) {
        setConnectionBadge("n8n Live Connected", "badge-ROUTINE");
      } else {
        setConnectionBadge(`Webhook Error (HTTP ${res.status})`, "badge-CRITICAL");
      }
    } catch (err) {
      if (err && err.name === "AbortError") {
        setConnectionBadge("Endpoint Timed Out (15s)", "badge-CRITICAL");
      } else {
        setConnectionBadge("Endpoint Unreachable (CORS / Network)", "badge-CRITICAL");
      }
    } finally {
      if (testWebhookBtn) testWebhookBtn.disabled = false;
    }
  }

  if (testWebhookBtn) {
    testWebhookBtn.addEventListener("click", checkEndpointHealth);
  }

  function setConnectionBadge(text, badgeClass) {
    connectionBadge.textContent = text;
    connectionBadge.className = `badge ${badgeClass}`;
  }

  function getSelectedSymptoms() {
    return Array.from(document.querySelectorAll('input[name="symptoms"]:checked')).map(
      (el) => el.value
    );
  }

  function evaluateTriagePreview(payload) {
    const complaintLower = (payload.chief_complaint || "").toLowerCase();
    const symptomSet = new Set((payload.symptoms || []).map((s) => s.toLowerCase()));
    const painLevel = Number(payload.pain_level) || 0;
    const enquiryType = payload.enquiry_type || "new_appointment";

    const redFlags = [];
    if (
      symptomSet.has("chest_pain") ||
      /chest pain|chest tightness|heart|angina|palpitation/.test(complaintLower)
    ) {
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
    } else if (
      symptomSet.has("chest_pain") ||
      /cardio|heart|blood pressure|chest/.test(complaintLower)
    ) {
      deptCode = "CARDIOLOGY";
      deptName = "Cardiology & Vascular Unit";
    } else if (
      symptomSet.has("neurological_headache") ||
      symptomSet.has("dizziness_fainting") ||
      /migraine|seizure|stroke|dizzy|nerve|headache/.test(complaintLower)
    ) {
      deptCode = "NEUROLOGY";
      deptName = "Neurology & Stroke Center";
    } else if (
      symptomSet.has("fracture_trauma") ||
      /fracture|sprain|joint|knee|back pain|bone|ankle|shoulder/.test(complaintLower)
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

  function showSummaryErrors(title, messages) {
    errorSummary.innerHTML = `<strong>${escapeHtml(
      title
    )}</strong><ul style="margin:6px 0 0;padding-left:18px;">${messages
      .map((m) => `<li>${escapeHtml(m)}</li>`)
      .join("")}</ul>`;
    errorSummary.classList.remove("hidden");
    errorSummary.scrollIntoView({ behavior: "smooth", block: "nearest" });
  }

  function setFieldError(fieldId, message) {
    const el = document.querySelector(`[data-error-for="${fieldId}"]`);
    if (el) el.textContent = message;
  }

  function validateForm() {
    clearErrors();
    const errors = [];
    const todayIST = getTodayIST();

    const fullName = document.getElementById("fullName").value.trim();
    const dob = document.getElementById("dob").value.trim();
    const phone = document.getElementById("phone").value.trim();
    const email = document.getElementById("email").value.trim();
    const chiefComplaint = document.getElementById("chiefComplaint").value.trim();
    const preferredDate = document.getElementById("preferredDate").value.trim();
    const consent = document.getElementById("consentCheck").checked;

    if (fullName.length < 2) {
      setFieldError("fullName", "Enter at least 2 characters.");
      errors.push("Patient full name is required (min 2 characters).");
    }

    if (!isRealDate(dob)) {
      setFieldError("dob", "Enter a valid calendar date of birth (YYYY-MM-DD).");
      errors.push("A valid calendar date of birth is required.");
    } else if (dob < "1900-01-01" || dob > todayIST) {
      setFieldError("dob", "Date of birth must be between 1900-01-01 and today.");
      errors.push("Date of birth must be between 1900-01-01 and today.");
    }

    if (preferredDate) {
      if (!isRealDate(preferredDate)) {
        setFieldError("preferredDate", "Enter a valid calendar preferred date.");
        errors.push("Preferred date must be a valid calendar date.");
      } else if (preferredDate < todayIST) {
        setFieldError("preferredDate", "Preferred date cannot be in the past.");
        errors.push("Preferred date cannot be in the past.");
      }
    }

    const phoneDigits = phone.replace(/\D/g, "");
    if (!/^[0-9+\-()\s.]+$/.test(phone) || phoneDigits.length < 7 || phoneDigits.length > 15) {
      setFieldError("phone", "Enter a valid phone number (7-15 digits).");
      errors.push("Valid phone number (7-15 digits) is required.");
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
      showSummaryErrors("Please fix the following:", errors);
      return false;
    }
    return true;
  }

  function upsertCaseInLocalStore(record) {
    try {
      const existing = JSON.parse(localStorage.getItem(STORAGE_KEY_CASES) || "[]");
      const filtered = existing.filter((c) => c.reference_code !== record.reference_code);
      filtered.unshift(record);
      localStorage.setItem(STORAGE_KEY_CASES, JSON.stringify(filtered.slice(0, 100)));
    } catch (_e) {
      // Ignore storage quota errors
    }
  }

  function showAcknowledgement(result, deliveryMode) {
    if (result.duplicate) {
      duplicateNoticeBanner.classList.remove("hidden");
    } else {
      duplicateNoticeBanner.classList.add("hidden");
    }

    document.getElementById("ackSummaryText").textContent = result.acknowledgement_message;
    document.getElementById("ackRefCode").textContent = result.reference_code;

    const badgeEl = document.getElementById("ackPriorityBadge");
    badgeEl.innerHTML = `<span class="badge badge-${escapeHtml(result.triage_level)}">${escapeHtml(
      result.triage_level
    )}</span>`;

    document.getElementById("ackDepartment").textContent =
      result.routed_department_name || result.routed_department_code;
    document.getElementById("ackSla").textContent = `${result.sla_minutes} minutes`;
    document.getElementById("ackDeliveryMode").textContent = deliveryMode;
    document.getElementById("ackStatus").textContent =
      result.validation_status === "NEEDS_REVIEW"
        ? `${result.status || "ACKNOWLEDGED"} (NEEDS MANUAL REVIEW)`
        : result.status || "ACKNOWLEDGED";

    if (result.clinical_disclaimer) {
      document.getElementById("ackDisclaimer").textContent = result.clinical_disclaimer;
    }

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

    const webhookBase = (webhookInput.value.trim() || DEFAULT_WEBHOOK_BASE).replace(/\/+$/, "");
    submitBtn.disabled = true;
    submitBtn.textContent = "Routing Enquiry...";
    clearErrors();

    try {
      const response = await fetchWithTimeout(`${webhookBase}/patient-intake`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });

      let data = {};
      try {
        data = await response.json();
      } catch (_parseErr) {
        throw new Error(`Server returned invalid response (HTTP ${response.status}).`);
      }

      if (!response.ok || !data.success) {
        const msgs =
          Array.isArray(data.errors) && data.errors.length > 0
            ? data.errors
            : [data.message || `Submission rejected (HTTP ${response.status}).`];
        if (data.review_instructions) {
          msgs.push(data.review_instructions);
        }
        setConnectionBadge(
          response.status >= 500 ? "Database / Server Error" : "Validation Rejected",
          "badge-CRITICAL"
        );
        showSummaryErrors("Enquiry was NOT submitted:", msgs);
        return;
      }

      setConnectionBadge("n8n Live Connected", "badge-ROUTINE");
      const savedRecord = {
        ...payload,
        ...data,
        follow_up_required:
          data.triage_level === "CRITICAL" ||
          data.triage_level === "URGENT" ||
          data.validation_status === "NEEDS_REVIEW" ||
          payload.enquiry_type === "follow_up",
        acknowledgement_sent: true,
      };
      upsertCaseInLocalStore(savedRecord);
      showAcknowledgement(
        data,
        data.duplicate ? "Live n8n + PostgreSQL (Existing 24h Match)" : "Live n8n + PostgreSQL"
      );
    } catch (err) {
      const isTimeout = err && err.name === "AbortError";
      setConnectionBadge(isTimeout ? "Request Timed Out" : "Endpoint Unreachable", "badge-CRITICAL");
      showSummaryErrors(
        isTimeout
          ? "Hospital Automation server timed out:"
          : "Unable to reach Hospital Automation endpoint:",
        [
          isTimeout
            ? `Request timed out after ${REQUEST_TIMEOUT_MS / 1000} seconds (${webhookBase}/patient-intake).`
            : `${err.message || "Network connection error"} (${webhookBase}/patient-intake).`,
          "Possible causes: the n8n workflow is not imported/published on the target server (causing n8n CORS preflight to fail with HTTP 500) or the server is unreachable.",
          "Your enquiry has NOT been registered in the hospital database. Please retry or contact hospital reception directly (if this is a medical emergency, call emergency services immediately).",
        ]
      );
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
    duplicateNoticeBanner.classList.add("hidden");
    form.classList.remove("hidden");
  });

  document.getElementById("resetBtn").addEventListener("click", () => {
    setTimeout(() => {
      clearErrors();
      updateLivePreview();
    }, 0);
  });
})();
