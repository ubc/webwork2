// ubc custom: a hardcopy comes back as a file download, so the page doesn't change while it is being generated,
// which can take minutes. Students who saw nothing happen clicked again, and every click started another hardcopy on
// the server. Show that the hardcopy is being generated, and ignore further submissions until the download starts.
//
// The server echoes the token sent in hardcopy_token back in a short-lived cookie with the file (see
// WeBWorK::Utils::HardcopyLimit::download_token), which is how the page knows that the download has started. If the
// hardcopy fails, the server replies with a page instead, which replaces this one.
(() => {
	const form = document.getElementById('hardcopy-form');
	const button = form?.querySelector('[name="generate_hardcopy"]');
	const tokenInput = form?.querySelector('input[name="hardcopy_token"]');
	if (!form || !button || !tokenInput || !form.dataset.downloadCookie) return;

	const POLL_MS = 1000;
	// The edge load balancer drops a request after 300 s without a response, so stop waiting after that.
	const GIVE_UP_MS = 310000;

	const status = document.createElement('div');
	status.classList.add('mt-2');
	status.setAttribute('role', 'status');
	status.setAttribute('aria-live', 'polite');
	button.after(status);

	let pollTimer = null;
	let giveUpTimer = null;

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
		pollTimer = giveUpTimer = null;
		delete form.dataset.generating;
		button.classList.remove('disabled');
		button.removeAttribute('aria-disabled');
		if (message) showStatus(message, false);
		else status.replaceChildren();
	};

	const cookieHasToken = (token) =>
		document.cookie.split(';').some((cookie) => cookie.trim() === `${form.dataset.downloadCookie}=${token}`);

	form.addEventListener('submit', (e) => {
		if (form.dataset.generating) {
			e.preventDefault();
			return;
		}

		const token = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 12)}`.replace(/[^a-z0-9]/g, '');
		tokenInput.value = token;
		form.dataset.generating = '1';

		// Don't disable the button now: a disabled submit button is left out of the form data, and the server needs
		// generate_hardcopy. Further submissions are stopped by the check above instead.
		setTimeout(() => {
			button.classList.add('disabled');
			button.setAttribute('aria-disabled', 'true');
			showStatus(form.dataset.generatingMessage, true);
		}, 0);

		pollTimer = setInterval(() => {
			if (cookieHasToken(token)) reset(form.dataset.startedMessage);
		}, POLL_MS);
		giveUpTimer = setTimeout(() => reset(form.dataset.slowMessage), GIVE_UP_MS);
	});

	// A page restored from the back/forward cache keeps its state, including a hardcopy that is no longer pending.
	window.addEventListener('pageshow', (e) => {
		if (e.persisted && form.dataset.generating) reset();
	});
})();
