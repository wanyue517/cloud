-- Components remain immutable file objects for storage/quota/GC, but belong to one photo.
-- Putting them below the photo makes existing subtree move/trash/restore operations atomic.
ALTER TABLE file_node ADD COLUMN live_photo_owner_id BIGINT NULL,
    ADD KEY idx_live_photo_owner (live_photo_owner_id);

CREATE TEMPORARY TABLE live_component_owners AS
SELECT component_id, MIN(photo_id) photo_id
FROM (
    SELECT p.video_node_id component_id, v.file_id photo_id
    FROM live_photo_pair p JOIN file_version v ON v.id=p.photo_version_id
    UNION ALL
    SELECT p.poster_node_id component_id, v.file_id photo_id
    FROM live_photo_pair p JOIN file_version v ON v.id=p.photo_version_id
    WHERE p.poster_node_id IS NOT NULL
) parts
GROUP BY component_id HAVING COUNT(DISTINCT photo_id)=1;

-- Never adopt a photo which itself owns components, or move data across spaces.
UPDATE file_node n JOIN live_component_owners o ON o.component_id=n.id
JOIN file_node photo ON photo.id=o.photo_id
LEFT JOIN (SELECT DISTINCT v.file_id FROM live_photo_pair p JOIN file_version v ON v.id=p.photo_version_id) owns ON owns.file_id=n.id
SET n.live_photo_owner_id=photo.id, n.parent_id=photo.id, n.hidden=photo.hidden,
    n.name=CONCAT('__live_',n.id,'_',RIGHT(n.name,200)),
    n.revision=n.revision+1
WHERE n.id<>photo.id AND n.space_id=photo.space_id AND n.node_type='FILE'
    AND n.deleted_at IS NULL AND photo.deleted_at IS NULL AND owns.file_id IS NULL;

DELETE c FROM file_node_closure c JOIN file_node n ON n.id=c.descendant_id
WHERE n.live_photo_owner_id IS NOT NULL;
INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth)
SELECT space_id,id,id,0 FROM file_node WHERE live_photo_owner_id IS NOT NULL;
INSERT IGNORE INTO file_node_closure(space_id,ancestor_id,descendant_id,depth)
SELECT n.space_id,c.ancestor_id,n.id,c.depth+1 FROM file_node n
JOIN file_node_closure c ON c.space_id=n.space_id AND c.descendant_id=n.live_photo_owner_id
WHERE n.live_photo_owner_id IS NOT NULL;
DROP TEMPORARY TABLE live_component_owners;

-- Correct MIME values written by earlier versions so originals retain their format on iOS save.
UPDATE file_version v JOIN file_node n ON n.id=v.file_id
SET v.mime_type=CASE WHEN LOWER(n.name) LIKE '%.heic' THEN 'image/heic' ELSE 'image/heif' END
WHERE v.mime_type='application/octet-stream' AND (LOWER(n.name) LIKE '%.heic' OR LOWER(n.name) LIKE '%.heif');
