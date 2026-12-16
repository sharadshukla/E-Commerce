import http from 'k6/http';
import { check, sleep } from 'k6';

// Application endpoint supplied at runtime.
const BASE_URL = __ENV.BASE_URL;

if (!BASE_URL) {
    throw new Error('BASE_URL environment variable is required.');
}

// Smoke test configuration.
export const options = {
    vus: 1,
    duration: '30s',

    thresholds: {
        http_req_failed: ['rate==0'],
        http_req_duration: ['p(95)<2000'],
        checks: ['rate==1'],
    },
};

// Virtual user workflow.
export default function () {
    const response = http.get(BASE_URL);

    check(response, {
        'Homepage returns HTTP 200': (r) => r.status === 200,
    });

    sleep(1);
}