import { runApplicationJourney, createSummary } from './common.js';

// Initial concurrent-user baseline, not a production capacity target.
export const options = {
    scenarios: {
        baseline_load: {
            executor: 'ramping-vus',
            startVUs: 0,
            stages: [
                { duration: '30s', target: 10 },
                { duration: '1m', target: 10 },
                { duration: '30s', target: 20 },
                { duration: '1m', target: 20 },
                { duration: '30s', target: 0 },
            ],
            gracefulRampDown: '15s',
        },
    },
    thresholds: {
        http_req_failed: ['rate<0.01'],
        http_req_duration: ['p(95)<2000'],
        checks: ['rate>0.99'],
    },
};

export default function () {
    runApplicationJourney();
}

export function handleSummary(data) {
    return createSummary(data, 'load');
}
