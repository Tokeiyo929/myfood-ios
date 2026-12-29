-- Run explicitly after deploying the directory-free Worker and verifying a backup.
-- The table owns its sequence and trigger. RESTRICT protects any external dependencies.
-- Keep the food_id=0 sync marker and the independent legacy columns on foods.
DROP TABLE IF EXISTS public.categories RESTRICT;
