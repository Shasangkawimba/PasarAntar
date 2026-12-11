import http from 'k6/http';
import { check, sleep } from 'k6';

// docker run --rm -i grafana/k6 run -e BASE_URL=https://pasarantar.shasangka.my.id - < scripts/k6-smoke.js
const BASE = __ENV.BASE_URL || 'https://pasarantar.shasangka.my.id';

export const options = {
    vus: 5,
    duration: '30s',
    thresholds: {
        http_req_failed: ['rate<0.01'],
        http_req_duration: ['p(95)<800'],
    },
};

export default function () {
    const health = http.get(`${BASE}/health`);
    check(health, {
        'health 200': (r) => r.status === 200,
        'health ok': (r) => r.json('status') === 'ok',
    });

    const login = http.get(`${BASE}/login`);
    check(login, { 'login 200': (r) => r.status === 200 });

    sleep(1);
}
