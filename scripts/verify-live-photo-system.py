"""Run Live Photo lifecycle/streaming tests in an isolated local MySQL schema."""
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
from urllib.parse import urlsplit
import yaml

ROOT = Path(__file__).resolve().parents[1]


def main():
    config = yaml.safe_load((ROOT / 'backend/application-local.yaml').read_text(encoding='utf-8'))['spring']['datasource']
    connection = urlsplit(config['url'].removeprefix('jdbc:'))
    if connection.hostname not in ('localhost', '127.0.0.1'):
        raise ValueError('Local MySQL is required for disposable test schemas')
    schema = 'cloud_live_test_' + secrets.token_hex(6)
    env = os.environ.copy()
    env.update({
        'MYSQL_PWD': str(config.get('password', '')),
        'LIVE_TEST_DB_URL': f'jdbc:mysql://{connection.netloc}/{schema}?connectionTimeZone=UTC&forceConnectionTimeZoneToSession=true',
        'LIVE_TEST_DB_USER': str(config['username']),
        'LIVE_TEST_DB_PASSWORD': str(config.get('password', '')),
    })
    mysql = [shutil.which('mysql') or 'mysql', '--protocol=TCP', '-h', connection.hostname,
             '-P', str(connection.port or 3306), '-u', str(config['username']), '--batch']

    def sql(statement):
        result = subprocess.run(mysql, input=statement, text=True, env=env, capture_output=True, timeout=20)
        if result.returncode:
            raise RuntimeError('Disposable-schema SQL failed: ' + result.stderr)
        return result.stdout

    sql(f'CREATE DATABASE {schema} CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;')
    print('Created disposable schema:', schema, flush=True)
    try:
        # Exercise the upgrade against existing pairs, including an ambiguous shared track.
        sql(f"""USE {schema};
CREATE TABLE file_node(id BIGINT PRIMARY KEY,space_id BIGINT,parent_id BIGINT,node_type VARCHAR(16),name VARCHAR(255),hidden BOOLEAN DEFAULT FALSE,revision BIGINT DEFAULT 0,deleted_at DATETIME NULL,UNIQUE KEY uq_name(space_id,parent_id,name));
CREATE TABLE file_version(id BIGINT PRIMARY KEY,file_id BIGINT,mime_type VARCHAR(255));
CREATE TABLE live_photo_pair(photo_version_id BIGINT,video_node_id BIGINT,video_version_id BIGINT,poster_node_id BIGINT,poster_version_id BIGINT);
CREATE TABLE file_node_closure(space_id BIGINT,ancestor_id BIGINT,descendant_id BIGINT,depth INT,PRIMARY KEY(space_id,ancestor_id,descendant_id));
INSERT INTO file_node(id,space_id,parent_id,node_type,name) VALUES (201,1,0,'FOLDER','album'),(101,1,201,'FILE','old.heic'),(102,1,201,'FILE','old.mov'),(103,1,201,'FILE','old.preview.jpg'),(104,1,0,'FILE','ordinary.jpg'),(105,1,0,'FILE','other.jpg'),(106,1,0,'FILE','another.jpg'),(107,1,0,'FILE','shared.mov');
INSERT INTO file_version VALUES (1001,101,'application/octet-stream'),(1002,102,'video/quicktime'),(1003,103,'image/jpeg'),(1005,105,'image/jpeg'),(1006,106,'image/jpeg');
INSERT INTO live_photo_pair VALUES (1001,102,1002,103,1003),(1005,107,1007,NULL,NULL),(1006,107,1007,NULL,NULL);
INSERT INTO file_node_closure VALUES (1,201,201,0),(1,101,101,0),(1,201,101,1),(1,102,102,0),(1,201,102,1),(1,103,103,0),(1,201,103,1);
""")
        migration = (ROOT / 'backend/cloud-api/src/main/resources/db/migration/V24__live_photo_components.sql').read_text(encoding='utf-8')
        sql(f'USE {schema};\n' + migration)
        checks = sql(f"""USE {schema};
SELECT COUNT(*) FROM file_node WHERE id IN (102,103) AND parent_id=101 AND live_photo_owner_id=101;
SELECT COUNT(*) FROM file_node_closure WHERE ancestor_id=201 AND descendant_id IN (102,103) AND depth=2;
SELECT COUNT(*) FROM file_node WHERE id IN (104,107) AND live_photo_owner_id IS NULL;
SELECT mime_type FROM file_version WHERE id=1001;
""")
        values = [line for line in checks.splitlines() if line in ('2', 'image/heic')]
        assert values == ['2', '2', '2', 'image/heic'], 'Legacy component migration failed'
        sql(f'USE {schema}; DROP TABLE file_node_closure,live_photo_pair,file_version,file_node;')
        print('PASS: legacy-pair ownership, closure, ambiguous-resource protection and HEIC MIME migration', flush=True)
        log = ROOT / 'test-results/live-photo-system-maven.log'
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open('w', encoding='utf-8') as output:
            result = subprocess.run([shutil.which('mvn') or 'mvn', '-B', '-pl', 'cloud-api', '-am',
                                    '-Dsurefire.failIfNoSpecifiedTests=false',
                                    '-Dtest=LivePhotoLifecycleTest,LivePhotoControllerTest,LivePhotoServiceTest,LivePhotoOriginalsTest,MotionPhotoReaderTest,MotionPhotoWriterTest,MediaStreamControllerTest,MediaPlaybackControllerTest,LivePhotoRecoveryTest',
                                    '-DargLine=-Xmx512m', 'test'], cwd=ROOT / 'backend', env=env,
                                   stdout=output, stderr=subprocess.STDOUT)
        lines = log.read_text(encoding='utf-8', errors='replace').splitlines()
        if result.returncode:
            print('\n'.join(lines[-60:]))
        else:
            print('\n'.join(line for line in lines if 'Tests run:' in line or 'BUILD SUCCESS' in line), flush=True)
        print('Full Maven log:', log, flush=True)
        return result.returncode
    finally:
        sql(f'DROP DATABASE {schema};')
        print('Removed disposable schema:', schema, flush=True)


if __name__ == '__main__':
    sys.exit(main())
