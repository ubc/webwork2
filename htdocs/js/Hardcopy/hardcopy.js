// ubc custom: a hardcopy comes back as a file download, so the page doesn't change while it is being generated,
// which can take minutes. Students who saw nothing happen clicked again, and every click started another hardcopy on
// the server. Show that the hardcopy is being generated, and ignore further submissions until the download starts.
//
// The form sends a random token in hardcopy_token, and with the file the server sends a cookie named after the token
// (see WeBWorK::Utils::HardcopyLimit::download_cookie_name), which is how the page knows that its download has
// started. If the hardcopy fails, the server replies with a page instead, which replaces this one.
(() => {
	const form = document.getElementById('hardcopy-form');
	const button = form?.querySelector('[name="generate_hardcopy"]');
	const tokenInput = form?.querySelector('input[name="hardcopy_token"]');
	if (!form || !button || !tokenInput || !form.dataset.downloadCookie || !navigator.cookieEnabled) return;

	const POLL_MS = 1000;
	// The edge load balancer drops a request after 300 s without a response, so stop waiting after that.
	const GIVE_UP_MS = 310000;

	const status = document.createElement('div');
	status.classList.add('mt-2');
	status.setAttribute('role', 'status');
	status.setAttribute('aria-live', 'polite');
	button.after(status);

	let cookieName = null;
	let pollTimer = null;
	let giveUpTimer = null;
	let resubmitting = false;

	const showStatus = (message, spinning) => {
		status.replaceChildren();
		if (spinning) {
			const spinner = document.createElement('span');
			spinner.classList.add('spinner-border', 'spinner-border-sm', 'me-2');
			spinner.setAttribute('aria-hidden', 'true');
			status.append(spinner);
		}
		status.append(message);
	};

	const reset = (message) => {
		clearInterval(pollTimer);
		clearTimeout(giveUpTimer);
		pollTimer = giveUpTimer = cookieName = null;
		delete form.dataset.generating;
		button.classList.remove('disabled');
		button.removeAttribute('aria-disabled');
		if (message) showStatus(message, false);
		else status.replaceChildren();
	};

	const checkDownloadStarted = () => {
		if (!cookieName || !document.cookie.split(';').some((cookie) => cookie.trim().startsWith(`${cookieName}=`)))
			return;
		document.cookie = `${cookieName}=; Max-Age=0; path=${form.dataset.downloadCookiePath || '/'}; SameSite=Lax`;
		reset(form.dataset.startedMessage);
	};

	form.addEventListener('submit', (e) => {
		// The submission started below, once the message has been shown.
		if (resubmitting) {
			resubmitting = false;
			return;
		}
		if (form.dataset.generating) {
			e.preventDefault();
			return;
		}
		// Other submit buttons in the form, such as the instructor form's "Refresh List", don't generate a hardcopy.
		if (e.submitter && e.submitter !== button) return;

		const token = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 12)}`.replace(/[^a-z0-9]/g, '');
		tokenInput.value = token;
		cookieName = `${form.dataset.downloadCookie}_${token}`;
		form.dataset.generating = '1';
		button.classList.add('disabled');
		button.setAttribute('aria-disabled', 'true');
		showStatus(form.dataset.generatingMessage, true);

		// Safari stops painting the page once a form submission starts, until the response arrives. So hold this
		// submission, let the message paint, then submit again with the same button so generate_hardcopy is sent.
		e.preventDefault();
		requestAnimationFrame(() =>
			requestAnimationFrame(() => {
				if (typeof form.requestSubmit === 'function') {
					resubmitting = true;
					form.requestSubmit(button);
				} else {
					const field = document.createElement('input');
					field.type = 'hidden';
					field.name = button.name;
					field.value = button.value;
					form.append(field);
					form.submit();
					field.remove();
				}
			})
		);

		pollTimer = setInterval(checkDownloadStarted, POLL_MS);
		giveUpTimer = setTimeout(() => reset(form.dataset.slowMessage), GIVE_UP_MS);
	});

	// Timers are slowed or paused in a background tab or on a locked phone, so check again when the page is shown.
	document.addEventListener('visibilitychange', () => {
		if (!document.hidden) checkDownloadStarted();
	});

	// A page restored from the back/forward cache keeps its state, including a hardcopy that is no longer pending.
	window.addEventListener('pageshow', (e) => {
		if (e.persisted && form.dataset.generating) reset();
	});
})();
