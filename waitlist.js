/*
 * Waitlist signup — sends name + email to a HubSpot form as a website lead.
 * Used by /waitlist and by the homepage "Join the first 150" section, so both land on the
 * same HubSpot form with the same lead marking.
 *
 * Markup: <form data-waitlist data-status="ID" data-done="ID"> holding inputs named
 * name, email and website (the hidden spam trap) and a submit button. data-status names the
 * status line; data-done names the element shown in place of the form after signing up
 * (its [data-waitlist-title] gets the person's first name).
 *
 * Uses HubSpot's public Forms submission API (no key on the page; the portal and form IDs
 * are public identifiers). Two rules of that API shape this file:
 *   - it rejects fields that aren't on the HubSpot form, so every name below must exist there;
 *   - it ignores the form's own hidden-field defaults, so the lead marking is sent from here.
 */
(function () {
  var HUBSPOT = {
    portalId: "343965634",
    formId: "99146a39-f945-4003-aec6-77421cd2b551", // "Website waitlist"
    // Hidden fields on the HubSpot form, sent with every signup. (Lifecycle stage can't be a
    // form field; HubSpot gives new form contacts its default stage, Lead.)
    hidden: {
      lead_source: "website",
    },
  };
  var EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

  function cookie(name) {
    var m = document.cookie.match(new RegExp("(?:^|; )" + name + "=([^;]*)"));
    return m ? decodeURIComponent(m[1]) : "";
  }

  function bind(form) {
    var nameInput = form.elements.namedItem("name");
    var emailInput = form.elements.namedItem("email");
    var trap = form.elements.namedItem("website");
    var button = form.querySelector('[type="submit"]');
    var status = document.getElementById(form.dataset.status);
    var done = document.getElementById(form.dataset.done);

    function show(kind, text) {
      status.className = "form-status" + (kind ? " " + kind : "");
      status.textContent = text || "";
    }

    function finish(firstName) {
      show("", "");
      form.hidden = true;
      done.hidden = false;
      var title = done.querySelector("[data-waitlist-title]");
      if (firstName) title.textContent = "You're on the list, " + firstName;
      title.focus();
    }

    form.addEventListener("submit", function (e) {
      e.preventDefault();
      var name = nameInput.value.trim().replace(/\s+/g, " ");
      var email = emailInput.value.trim();

      if (!name) { show("error", "Please enter your name."); nameInput.focus(); return; }
      if (!EMAIL.test(email)) { show("error", "Please enter a valid email address."); emailInput.focus(); return; }

      var parts = name.split(" ");
      var firstName = parts.shift();
      // A bot filled the hidden field: look successful, send nothing.
      if (trap.value) { finish(firstName); return; }

      var fields = [
        { objectTypeId: "0-1", name: "firstname", value: firstName },
        { objectTypeId: "0-1", name: "lastname", value: parts.join(" ") },
        { objectTypeId: "0-1", name: "email", value: email },
      ];
      Object.keys(HUBSPOT.hidden).forEach(function (k) {
        fields.push({ objectTypeId: "0-1", name: k, value: HUBSPOT.hidden[k] });
      });
      var context = { pageUri: location.href, pageName: document.title };
      var hutk = cookie("hubspotutk"); // only present if HubSpot tracking is on the page
      if (hutk) context.hutk = hutk;

      button.disabled = true;
      show("loading", "Joining");

      fetch(
        "https://api.hsforms.com/submissions/v3/integration/submit/" +
          HUBSPOT.portalId + "/" + HUBSPOT.formId,
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ fields: fields, context: context }),
        }
      )
        .then(function (res) {
          if (res.ok) {
            // Conversion count for Google Analytics on pages that load it: the form's id only,
            // never the name or email.
            if (typeof window.gtag === "function") window.gtag("event", "generate_lead", { form_id: form.id || "waitlist" });
            finish(firstName);
            return;
          }
          return res.json().catch(function () { return {}; }).then(function (body) {
            var bad = (body.errors || []).some(function (x) { return /EMAIL/.test(x.errorType || ""); });
            throw new Error(bad ? "email" : "server");
          });
        })
        .catch(function (err) {
          button.disabled = false;
          show(
            "error",
            err && err.message === "email"
              ? "That email address doesn't look right. Please check it and try again."
              : "Something went wrong. Please try again, or email amrit@nutrics.ca and we'll add you."
          );
        });
    });
  }

  Array.prototype.forEach.call(document.querySelectorAll("form[data-waitlist]"), bind);
})();
