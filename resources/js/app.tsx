import '../css/app.css';
import '../css/pasar_antar.css';
import './bootstrap';

import { createInertiaApp, type ResolvedComponent } from '@inertiajs/react';
import { resolvePageComponent } from 'laravel-vite-plugin/inertia-helpers';
import { createRoot } from 'react-dom/client';

const appName = import.meta.env.VITE_APP_NAME || 'Laravel';
const pages = import.meta.glob<{ default: ResolvedComponent }>('./Pages/**/*.tsx');

createInertiaApp({
    title: (title) => `${title} - ${appName}`,
    // Inertia 3 wants the component itself, not the module that wraps it.
    resolve: async (name) => (await resolvePageComponent(`./Pages/${name}.tsx`, pages)).default,
    setup({ el, App, props }) {
        const root = createRoot(el as HTMLElement);

        root.render(<App {...props} />);
    },
    progress: {
        color: '#4B5563',
    },
});
