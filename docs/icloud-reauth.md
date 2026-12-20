# Pause on expired iCloud trust

When rclone explicitly reports an expired trust token, pause filesystem requests for that named remote across Nimbus and Finder, including subsequent probes and relaunches. Keep other clouds running. Do not infer expiry from HTTP 503, general permission errors or timeouts. Leave configuration calls available.

Use the existing Home and menu bar sign-in prompts. Route sidebar recovery there too. For iCloud, continue the existing remote's configuration with Apple's verification code. Keep the pause through cancellation or failure. Clear it after successful sign-in or removal and refresh the cloud. Never persist the code in Nimbus.

Verify with simulated RC responses and scripted configuration steps. Check isolation, persistence, recovery, cancellation and transient errors without a live Apple account.
