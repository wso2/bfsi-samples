// How the workflows' steps recover from failures (Choreo Integrator shows these on each step):
//   SAFE_RETRY     steps that are safe to repeat (reads, notifications, audit, closing a case): retried automatically
//   AGENT_RETRY    the agent call: retried once, then the Insights team decides (retry or stop) in a review task
//   UPGRADE_RETRY  the card upgrade in the bank: retried, then the Card Centre decides in a review task
// Opening a customer's case is not retried: each start opens a new case workflow.
import ballerina/workflow;

final workflow:AutoRetry SAFE_RETRY = {maxRetries: 3, retryDelay: 2, retryBackoff: 2, maxRetryDelay: 30};

final workflow:RetryBeforeReview AGENT_RETRY = {
    maxRetries: 1,
    retryDelay: 30,
    userRoles: ["INSIGHTS_ANALYST", "CARD_OFFICER"],
    title: "The card offer agent did not answer",
    description: "The agent failed twice for this promotion. Retry it, or stop the campaign."
};

final workflow:RetryBeforeReview UPGRADE_RETRY = {
    maxRetries: 3,
    retryDelay: 5,
    userRoles: "CARD_OFFICER",
    title: "The card upgrade did not go through",
    description: "The bank's card system did not complete the approved upgrade. Retry it, or close the case."
};
