import { runApplicationJourney, createSummary } from './common.js';

export const options = {
    vus: 1,
    duration: '30s',

    thresholds: {
        http_req_failed: ['rate==0'],
        http_req_duration: ['p(95)<2000'],
        checks: ['rate==1'],
    },
};

export default function () {
    runApplicationJourney();
}

export function handleSummary(data) {
    return createSummary(data, 'smoke');
}
