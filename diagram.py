"""Architecture diagram for the Multi-Region Failover Manager.

Usage: pip install diagrams, then python3 diagram.py
Requires graphviz (brew install graphviz).
"""

from diagrams import Cluster, Diagram, Edge
from diagrams.aws.compute import Lambda
from diagrams.aws.database import RDS
from diagrams.aws.integration import Eventbridge, SNS
from diagrams.aws.management import Cloudwatch
from diagrams.aws.network import APIGateway, Route53
from diagrams.aws.security import SecretsManager
from diagrams.onprem.client import Users

with Diagram(
    "Multi-Region Failover Manager",
    filename="docs/architecture",
    show=False,
    direction="TB",
):
    users = Users("Clients")
    dns = Route53("Route 53\nfailover routing\n+ health check")

    users >> dns

    with Cluster("us-east-1 (primary)"):
        api_primary = APIGateway("HTTP API")
        app_primary = Lambda("Order API")
        db_primary = RDS("PostgreSQL\nprimary")
        secret = SecretsManager("DB credentials")
        alarm = Cloudwatch("Health check\nalarm")
        events_primary = Eventbridge("EventBridge\nrule")

        api_primary >> app_primary >> db_primary
        app_primary >> secret
        alarm >> events_primary

    with Cluster("us-west-2 (standby)"):
        api_secondary = APIGateway("HTTP API")
        app_secondary = Lambda("Order API")
        db_replica = RDS("PostgreSQL\nread replica")
        secret_replica = SecretsManager("Replicated\nsecret")
        events_secondary = Eventbridge("EventBridge\nrule")
        failover = Lambda("Failover\nmanager")
        topic = SNS("Failover\nevents")

        api_secondary >> app_secondary >> db_replica
        app_secondary >> secret_replica
        events_secondary >> failover
        failover >> topic

    dns >> Edge(label="healthy") >> api_primary
    dns >> Edge(label="on failure", style="dashed") >> api_secondary
    db_primary >> Edge(label="async replication") >> db_replica
    dns >> Edge(label="status metric") >> alarm
    events_primary >> Edge(label="cross-region") >> events_secondary
    failover >> Edge(label="promote", style="dashed") >> db_replica
    secret >> Edge(label="replicated") >> secret_replica
